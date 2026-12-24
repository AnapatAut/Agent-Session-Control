// The dashboard page over its API (GET api/state, GET api/past?q=, GET api/events?id=, POST
// api/action), in the look
// of the serve dashboard: a list of sessions, and a details sheet for each where every action is.
// Every value from the server is user text (titles, folders): it is set as textContent only.
"use strict";
const token = document.querySelector('meta[name="asctl-token"]').content;
// The version of the server that sent this page (asctl --version's): followRelease() below.
let pageVer = pageVersion(document);
function pageVersion(doc) { const m = doc.querySelector('meta[name="asctl-version"]'); return m && typeof m.content === "string" ? m.content : ""; }
const $ = (id) => document.getElementById(id);
const STALE_MS = 20000;  // no good update for this long: the warning triangle
const WATCH_LATE_S = 300;  // the watcher runs every 30 s: no run for this long, and it has stopped
const HIST_FIRST = 5, HIST_PAGE = 50;  // a sheet's history: the newest lines, then this many more at a time

let S = null;            // the last state from the server
let past = [];           // past conversations for the search box
let filter = "all";      // the chip pressed
let sheetOf = null;      // {kind: "fav" | "active" | "past" | "new", key}, while the sheet is open
let sheetSig = "";       // the data the open sheet was drawn from: redrawn only when it changes
const pending = new Set();  // ids with an action running: their controls stay disabled across redraws
const hist = new Map();     // id4: its events (newest first), for its open sheet
const histOpen = new Map(); // id4: how many lines of its history are open (after Show more)
let histV = null;           // the event log's version (state.events_v) the open sheet's history is from
let lastOk = Date.now(), lastOkTime = null;

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined && text !== null && text !== "") e.textContent = String(text);
  if (cls) e.className = cls;
  return e;
}
function kids(parent, ...children) { for (const c of children) if (c) parent.append(c); return parent; }

// --- formatting ------------------------------------------------------------------------------
function bytes(n) {
  return n >= 1 << 20 ? size(n / 1024) : Math.max(1, Math.round(n / 1024)) + " KB";
}
function size(kb) {
  if (!kb) return "";
  return kb >= 1024 * 1024 ? (kb / 1024 / 1024).toFixed(1) + " GB" : Math.round(kb / 1024) + " MB";
}
// "used / total", the unit once when both have the same: 15.1 / 15.3 GB, 512 MB / 2.0 GB. The spaces
// narrow and no-break (U+202F): room around the slash, and never a line break there.
const SLASH = "\u202f/\u202f";
function pair(a, b) {
  const sa = size(a) || "0 MB", sb = size(b), [na, ua] = sa.split(" "), ub = sb.split(" ")[1];
  return ua === ub ? na + SLASH + sb : sa + SLASH + sb;
}
// Swap is shown, never gated on. Amber from SWAP_HI% used: free swap at earlyoom's default limit
// (-s 10) or under, so only memory is left before its next kill. null: memory itself is unknown.
// The pill wraps only after SWAP and before its share (the figures' spaces no-break); its pop-over
// (swap by whom) only once it shows 1 MB or more in use (SWAP_OPEN kB, as size() rounds: open, used),
// never one that says only 0 MB.
const SWAP_HI = 90, SWAP_OPEN = 512;
function swapView(m) {
  if (!m.total_kb) return null;
  const total = m.swap_total_kb;  // not a positive number (none, or a bad reading): no swap
  if (!(Number.isFinite(total) && total > 0)) return { pill: "NO SWAP", hi: false, open: false, used: 0 };
  const free = Math.min(total, Math.max(0, Number.isFinite(m.swap_free_kb) ? m.swap_free_kb : 0));
  const used = total - free, pct = Math.round(used / total * 100);  // divided first: 0 to 100, never Infinity
  return { pill: `SWAP ${pair(used, total).replace(/ /g, "\u00a0")} (${pct}%)`, hi: pct >= SWAP_HI, open: used >= SWAP_OPEN, used };
}
// Swap in use by whom, for the swap pill's pop-over: you (your fair share), other login users (an
// estimate), the system (the rest), each as shown (shares: they add up to swap in use as shown), and
// your biggest in it (names and sizes). null: no pop-over (swapView not open, or an older server).
function swapUse(s, sv) {
  const w = (s.top || {}).swap, kb = w ? [w.mine_kb, w.users_kb, w.system_kb] : [];
  if (!sv || !sv.open || !kb.every((v) => Number.isFinite(v) && v >= 0) || !kb.length || !Array.isArray(w.mine)) return null;
  const shown = shares(kb, sv.used);
  return { who: ["You", "Others", "System"].map((name, i) => ({ name, kb: kb[i], shown: shown[i] })),
           mine: w.mine.filter((p) => p && typeof p.name === "string" && Number.isFinite(p.swap_kb) && p.swap_kb > 0) };
}
// The memory a list of favorites uses ("" when none is known).
function usage(favs) { return size(favs.reduce((a, e) => a + (e.mem_kb || 0), 0)); }
function tilde(p) {
  const h = S && S.home;
  if (!p) return "";
  return h && (p === h || p.startsWith(h + "/")) ? "~" + p.slice(h.length) : p;
}
// times on the 24-hour clock, whatever the phone's locale
const pad = (n) => String(n).padStart(2, "0");
function hm(d) { return pad(d.getHours()) + ":" + pad(d.getMinutes()); }
function hms(d) { return hm(d) + ":" + pad(d.getSeconds()); }
// "4 Nov 2026, 11:27:42"
function stamp(d) { return d.toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric" }) + ", " + hms(d); }
function full(ts) {
  if (!ts) return "";
  const d = new Date(ts * 1000);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${hms(d)}`;
}
function when(ts) {
  if (!ts) return "";
  const d = new Date(ts * 1000), now = new Date();
  const day = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((day(now) - day(d)) / 86400000);
  if (diff === 0) return "today " + hm(d);
  if (diff === 1) return "yesterday " + hm(d);
  return d.toLocaleDateString([], { day: "numeric", month: "short", year: d.getFullYear() === now.getFullYear() ? undefined : "numeric" });
}
// What claude itself last wrote: its status, why it waits, and since when (to the second).
function statusText(x) {
  if (!x.status) return "";
  const [label] = STATUS[x.status] || STATUS.unknown;
  // what claude waits for (a prompt it names no reason for: a question or a command to approve),
  // or what it still runs while idle
  const why = x.waiting_for || x.task || (x.status === "waiting" ? "a prompt in its pane" : "");
  return label + (why ? " (" + why + ")" : "") +
    (x.status_at ? " since " + hms(new Date(x.status_at * 1000)) : "");
}
function ago(ts) {
  const s = Date.now() / 1000 - ts;
  if (s < 3600) return Math.max(1, Math.round(s / 60)) + " min ago";
  if (s < 86400) return Math.round(s / 3600) + " h ago";
  if (s < 86400 * 14) { const n = Math.round(s / 86400); return n + (n === 1 ? " day ago" : " days ago"); }
  return when(ts);
}
const STATUS = { busy: ["Working", "busy"], idle: ["Idle", "idle"], waiting: ["Waiting for you", "wait"],
                 shell: ["Shell", "idle"], unknown: ["Running", "idle"] };

// What asctl boot says the next favorite it brings back waits for (asc/boot.py), in words.
function bootWhy(why) {
  if (/^memory: (watched for under|down to|[0-9.]+% available, a start needs)/.test(why))
    return `Starts once memory has stayed under ${startLimit()}% used for 30 s.`;
  if (why.startsWith("network")) return "Starts once claude.ai answers (at most 2 min).";
  if (why.startsWith("pause") || !why) return "Starts in a moment.";
  why = why.replace(/^memory: /, "");
  return why.charAt(0).toUpperCase() + why.slice(1) + ".";
}

// An On, Off, restart or trust of asctl's running on a favorite (e.mark, from the server: by
// this page, another, the command line, boot or the watcher): shown in place of the states it
// passes through, never under attention. Only asctl's own action has one.
const MARK = {
  starting: ["Starting…", "on", "asctl is starting it: its claude is not up yet."],
  stopping: ["Stopping…", "off", "asctl is turning it off."],
  restarting: ["Restarting…", "on", "asctl is restarting it, on the same conversation: its claude is not up yet."] };

// What a favorite's state means on the page: which list, the dot, a label, why (on the row and
// in the sheet), a hint (the row only: the sheet says it in Status) and sheetWhy (the sheet only).
// an off favorite with resurrect on: its tag's title and label end with it, and its sheet's line begins with it
const RES_OFF = "Off now: a reboot brings back only favorites that were on";
const RES_ON = "Resurrect on: a reboot brings it back";  // the tag's title otherwise
function look(e) {
  const st = e.state || "";
  const code = (st.match(/\((\d+)\)/) || [])[1];
  if (MARK[e.mark]) return { group: MARK[e.mark][1], dot: "busy", label: MARK[e.mark][0], why: MARK[e.mark][2] };
  if (st === "unknown") return { group: "attention", dot: "wait", label: "Unknown",
    why: "tmux did not answer, so whether it runs is not known. Nothing is changed until tmux answers." };
  if (st === "on") {
    if (e.claudes > 1) return { group: "attention", dot: "bad", label: e.claudes + " claudes",
      why: `${e.claudes} claudes run in its tmux session; Off would end them all.` };
    const [label, dot] = STATUS[e.status] || STATUS.unknown;
    const hint = e.status === "waiting"
      ? (e.waiting_for || "A prompt in its pane") + (e.status_at ? ", since " + hm(new Date(e.status_at * 1000)) : "") : "";
    return { group: "on", dot, label, hint };
  }
  if (st === "duplicate") return { group: "attention", dot: "bad", label: "Duplicate",
    why: "Two or more claudes hold its conversation. Restart in tmux ends them all and starts one; asctl does nothing about it by itself." };
  if (st.startsWith("on (outside")) return { group: "attention", dot: "wait", label: "Running outside its tmux",
    why: e.outside ? `Its claude runs in ${e.outside.text}, not in tmux session ${e.tmux}.`
                   : `Its claude runs, but not in tmux session ${e.tmux}.` };
  if (st.startsWith("ended by a signal")) return { group: "attention", dot: "bad", label: "Ended unexpectedly",
    why: `Claude was ended by a signal (${code}); its tmux session is still up. Restart in tmux starts it there again; Off closes it.` };
  if (st === "waiting for trust") return { group: "attention", dot: "wait", label: "Waiting for trust",
    why: `Claude Code asks whether to trust ${tilde(e.cwd)}. Trust folder lets claude start there; Off closes it.` };
  if (st === "waiting at a prompt") return { group: "attention", dot: "wait", label: "Waiting at a prompt",
    why: (e.prompt ? `Claude Code asks: “${e.prompt}”. Answer it in its pane`
                   : "Its claude has not come up: Claude Code may ask something in its pane")
         + ` (tmux attach -t =${e.tmux}); Off closes it.` };
  if (st.startsWith("tmux up") && code === "0") return { group: "off", dot: "", label: "Ended by you",
    why: "Ended by you (exit 0); its tmux session is still up. Restart in tmux starts it again; Off closes the session." };
  if (st.startsWith("tmux up")) return { group: "attention", dot: "wait", label: "Claude ended",
    why: `Claude ended${code ? " (exit " + code + ")" : ""}; its tmux session is still up. Restart in tmux starts it there again; Off closes it.` };
  const boot = S && S.boot ? S.boot.todo : [];
  if (boot.includes(e.id4) && !isOn(e)) return { group: "attention", dot: "wait", label: "Coming back",
    why: boot.find((id) => S.favorites.some((f) => f.id4 === id && !isOn(f))) === e.id4 ? bootWhy(S.boot.why)
                                                                                    : "Waits its turn: one start at a time." };
  if (st === "off (wanted on)") return { group: "attention", dot: "wait", label: "Off, wanted on",
    why: "It should be on but is not: a reboot without resurrect, or a start that failed." };
  // off with resurrect on: a reboot brings back only favorites that were on (asctl boot), so not this
  // one. Its row says it by its amber tag (no line: the row keeps its height), its sheet in words.
  return { group: "off", dot: "", label: e.last_off ? "off since " + when(e.last_off) : "off",
           why: "", resOff: !!e.resurrect, sheetWhy: e.resurrect ? RES_OFF + ", so not this one until it is turned on." : "" };
}
const isOn = (e) => e.state === "on" || e.state === "duplicate" || (e.state || "").startsWith("on (");
// On or Off for the chips and the filter: one asctl is starting or restarting is On, one it is
// turning off Off (MARK), as their sections list them; else by its state (one under Needs
// attention, as two claudes, counts by its state too).
const onNow = (e) => MARK[e.mark] ? MARK[e.mark][1] === "on" : isOn(e);
// The chips' figures: all, On and Off, each favorite counted once.
function counts(favs) {
  const on = favs.filter(onNow).length;
  return { all: favs.length, on, off: favs.length - on };
}

// --- the list --------------------------------------------------------------------------------
// Rows are kept by key across refreshes (every 5 s): one whose content is unchanged is not touched,
// and a changed one keeps its element, so a tap that spans a refresh still reaches its row.
const rows = new Map(), used = new Set();
function rowEl(key, open, dotCls, name, id, sub, meta, why, whyCls) {
  const r = el("div", null, "row");
  const nm = el("div", name, "nm");
  if (id) nm.append(el("span", "#" + id, "id"));
  const cwd = el("div", sub, "cwd mono");
  cwd.title = sub;  // the whole line on hover when it ends in ...
  const head = kids(el("div", null, "head"), el("span", null, "dot " + dotCls), kids(el("div"), nm, cwd));
  r.append(head, kids(el("div", null, "meta"), ...meta), el("span", "›", "sw"));
  if (why) r.append(el("div", why, "why " + (whyCls || "")));
  r.setAttribute("aria-label", name + (id ? " " + id : ""));
  used.add(key);
  const sig = r.outerHTML, old = rows.get(key);  // outerHTML is only read, to compare
  if (old) {
    if (old.sig !== sig) { old.el.replaceChildren(...r.childNodes); old.el.setAttribute("aria-label", r.getAttribute("aria-label")); old.sig = sig; }
    return old.el;
  }
  r.tabIndex = 0;
  r.setAttribute("role", "button");
  r.dataset.fk = key;
  r.addEventListener("click", open);
  // Enter on keydown, Space on keyup, as a native button: a keyup after the sheet moved the focus
  // must not press the sheet's close button
  r.addEventListener("keydown", (ev) => { if (ev.key === "Enter") { ev.preventDefault(); open(); } else if (ev.key === " ") ev.preventDefault(); });
  r.addEventListener("keyup", (ev) => { if (ev.key === " ") { ev.preventDefault(); open(); } });
  rows.set(key, { el: r, sig });
  return r;
}
// Forget the rows of these lists that the last render did not use.
function sweepRows(...prefixes) {
  for (const k of [...rows.keys()]) if (prefixes.some((p) => k.startsWith(p)) && !used.has(k)) rows.delete(k);
  for (const k of [...used]) if (prefixes.some((p) => k.startsWith(p))) used.delete(k);
}
function tag(text, cls) { return el("span", text, "tag " + (cls || "")); }
// remote control: live (lime), on but not live in a running claude (amber), on for its next start (a
// lime ring while the session is not on; its button then changes only the setting)
function rcState(e) {
  if (!isOn(e)) return e.rc ? "set" : "";
  return e.rc_live ? "live" : e.rc ? "down" : "";
}
const RC_SAYS = { live: "Remote control live", down: "Remote control on, not live now", set: "Remote control on from its next start" };
// Moving a row or rebuilding a chip drops the keyboard focus to the page: put it back.
function keepFocus(draw) {
  const fk = document.activeElement && document.activeElement.dataset ? document.activeElement.dataset.fk : null;
  draw();
  if (fk && document.activeElement === document.body) {
    const t = document.querySelector(`[data-fk="${CSS.escape(fk)}"]`);
    if (t) t.focus({ preventScroll: true });
  }
}

// claude's permission modes, as the page names them
const MODE = { auto: "Auto", manual: "Manual", default: "Manual", acceptEdits: "Accept edits", dontAsk: "Don't ask",
               plan: "Plan", bypassPermissions: "Skip permissions" };
const MODE_TAG = { manual: "asks first", default: "asks first", acceptEdits: "accept edits", dontAsk: "don't ask",
                   plan: "plan" };  // skip has no tag either (not on the main list)

// Claude Code's cleanup (asc/cli.py keep_days): a favorite whose conversation it deleted (gone: a
// start is refused, a new one asked for), and the warning from WARN_DAYS before it may
const WARN_DAYS = 7;
// A favorite's launcher (asctl launcher): run in claude's place. Shown, never set here (a page must
// not choose what runs). launcher_why: why it can't be used now, which refuses every start.
const LAUNCHER_BAD = "Its launcher can't be used: it won't start";
const launcherName = (p) => p.slice(p.lastIndexOf("/") + 1);
const homeless = (t) => S && S.home ? t.split(S.home + "/").join("~/") : t;
function launcherText(e) {
  return `Its launcher ${tilde(e.launcher)} can't be used: ${homeless(e.launcher_why)}. It won't start (no plain claude instead) ` +
    `until it is fixed, or cleared: asctl launcher ${e.id4} -`;
}
const GONE = "Its conversation is gone: Claude Code deleted its transcript (its cleanup deletes one not used for " +
  "cleanupPeriodDays, 30 days by default). Turning it on would start an empty one.";
function dayMonth(ts) { return new Date(ts * 1000).toLocaleDateString([], { day: "numeric", month: "short" }); }
// days left before Claude Code may delete its conversation (0: any time now); null outside the warning
function deleteSoon(e) {
  if (e.gone || typeof e.delete_at !== "number" || !S.keep) return null;
  const left = e.delete_at - Date.now() / 1000;
  return left < WARN_DAYS * 86400 ? Math.max(0, Math.ceil(left / 86400)) : null;
}
function soonText(e) {
  const k = S.keep, n = deleteSoon(e);
  const src = k.where === "the default" ? "Claude Code's default; cleanupPeriodDays sets it" : "cleanupPeriodDays in " + k.where;
  return `Claude Code can delete this conversation from ${dayMonth(e.delete_at)} (${n ? "in " + n + (n === 1 ? " day" : " days") : "any time now"}): ` +
    `it was last written ${dayMonth(e.delete_at - k.days * 86400)}, and transcripts are kept ${k.days} days (${src}). ` +
    `A message in it starts the ${k.days} days again.`;
}

function favRow(e) {
  const l = look(e);
  const meta = [el("span", l.label, "st " + (l.dot || ""))];
  if (isOn(e) && e.mem_kb) meta.push(tag(size(e.mem_kb)));
  const rs = rcState(e);
  if (rs) { const t = tag("rc", "rc " + rs); t.title = RC_SAYS[rs]; meta.push(t); }
  if (e.resurrect) {  // only its heartbeat (the sheet's Resurrect shows the same): its title and label say it
    const t = kids(tag("", "beat " + (l.resOff ? "wait" : "")), pulseIcon()), says = l.resOff ? "Resurrect on. " + RES_OFF : RES_ON;
    t.title = says;
    t.setAttribute("role", "img");
    t.setAttribute("aria-label", says);
    meta.push(t);
  }
  const m = MODE_TAG[isOn(e) ? e.mode_used : e.mode_next];  // auto has no tag
  if (m) meta.push(tag(m));
  const n = deleteSoon(e);
  if (e.gone) { const t = tag("conversation deleted", "bad"); t.title = GONE; meta.push(t); }
  else if (n !== null) { const t = tag(n ? `deleted in ${n} d` : "deleted soon", "wait"); t.title = soonText(e); meta.push(t); }
  if (e.launcher) {
    const t = tag(launcherName(e.launcher), "run mono" + (e.launcher_why ? " bad" : ""));
    t.title = e.launcher_why ? launcherText(e) : "Launcher: " + tilde(e.launcher);
    meta.push(t);
  }
  const lbad = !l.why && e.launcher_why ? LAUNCHER_BAD : "";
  return rowEl("fav:" + e.id4, () => openSheet("fav", e.id4), l.dot, e.name, e.id4, tilde(e.cwd), meta, l.why || lbad || l.hint,
               lbad ? "bad" : l.whyCls || (l.dot === "wait" ? "wait" : ""));
}

// A list under its header: the title, the count, and a note if given (On: the memory its rows use).
function section(title, pillCls, rows, note) {
  if (!rows.length) return [];
  const h = kids(el("div", title, "sect"), el("span", rows.length, "pill " + pillCls), note ? el("span", note, "use") : null);
  return [h, kids(el("div", null, "list"), ...rows)];
}

// The memory the favorites listed under On use (its header shows it; "" when none is known).
function onUse(favs) { return usage(favs.filter((e) => shown(e) && look(e).group === "on")); }
function shown(e) {
  if (filter === "on") return onNow(e);
  if (filter === "off") return !onNow(e);
  return true;
}

// Parts of what is in use (used, kB) as shown: rounded to tenths of a GB so they add up to used as
// shown (largest remainder: the parts rounded down, the tenths left over to the biggest fractions);
// a part under 1.0 GB in MB. Parts that add up to more than used: each rounded on its own.
function shares(kbs, used) {
  const T = 1048576 / 10, t = kbs.map((v) => v / T), f = t.map(Math.floor);
  const left = Math.round(Number((used / 1048576).toFixed(1)) * 10) - f.reduce((a, b) => a + b, 0);
  if (left >= 0 && left <= kbs.length) [...t.keys()].sort((a, b) => (t[b] - f[b]) - (t[a] - f[a])).slice(0, left).forEach((i) => f[i]++);
  else t.forEach((v, i) => { f[i] = Math.round(v); });
  return kbs.map((v, i) => (f[i] >= 10 ? (f[i] / 10).toFixed(1) + " GB" : size(v) || "0 MB"));
}
// The memory in use, by whom, for the bar and its key: you (exact), other login users (an estimate:
// the card's note says so), the system (the rest): key, name, the name's end a wrapped key drops,
// kB, and the figure shown (shares); null when not known (memory unknown, or an older server).
function useView(s) {
  const m = s.memory, t = s.top || {}, kb = [t.mine_kb, t.users_kb, t.system_kb];
  if (!m.total_kb || !kb.every((v) => Number.isFinite(v) && v >= 0)) return null;
  const shown = shares(kb, m.total_kb - m.avail_kb);
  return [{ k: "you", name: "You", end: "" }, { k: "users", name: "Others", end: "" }, { k: "sys", name: "Sys", end: "tem" }]
    .map((p, i) => ({ ...p, kb: kb[i], shown: shown[i] }));
}
// The key on one line says System; if it wraps (a narrow phone, long figures), Sys. Measured each
// time (drawn, or the window resized): back to System once it fits again.
function fitKey() {
  const k = $("mem-key"), items = k.children;
  if (k.hidden || !items || items.length < 2) return;
  k.classList.remove("short");
  k.classList.toggle("short", items[items.length - 1].offsetTop > items[0].offsetTop);
}
// The memory card's three pop-overs, one open at a time: your biggest in RAM (the key opens it), the
// note on the numbers (the i) and swap by whom (the swap pill, while it has one). Kept open across
// redraws; closed by its button again, by another opening, by a click elsewhere, or by Esc; the swap
// one also once its pill shows 0 MB in use again (plain). POPS: which -> [its button, the pop-over].
const POPS = { top: ["mem-key", "mem-top"], note: ["mem-about", "mem-note"], swap: ["swap", "mem-swap"] };
let memPop = null;
function setMemPop(which) {
  memPop = which;
  for (const [k, [btn]] of Object.entries(POPS)) $(btn).setAttribute("aria-expanded", String(which === k));
  placePops();
}
function toggleMemPop(which) { setMemPop(memPop === which ? null : which); }
// Each pop-over under its button, inside the card's width, its arrow at what opened it (the key's
// first part, You; the i's middle; 24px into the swap pill, by its SWAP); hidden when not the open
// one, or its button hidden (memory unknown), off (a plain swap pill) or empty. Offsets: a button's
// from the card (positioned); You's from the key (positioned too).
function placePops() {
  for (const [k, [btnId, popId]] of Object.entries(POPS)) {
    const p = $(popId), b = $(btnId), you = k === "top" ? b.firstElementChild : b;
    p.hidden = memPop !== k || b.hidden || b.disabled || !you;
    if (p.hidden) continue;
    const x = k === "top" ? b.offsetLeft + you.offsetLeft + 10 : k === "swap" ? b.offsetLeft + 24 : b.offsetLeft + b.offsetWidth / 2;
    const left = Math.max(8, Math.min(x - 20, $("mem").clientWidth - p.offsetWidth - 8));
    p.style.left = left + "px";
    p.style.top = b.offsetTop + b.offsetHeight + 10 + "px";  // the arrow's tip (8.5px up) clear of the button
    p.style.setProperty("--arrow", Math.max(10, x - 6 - left) + "px");
  }
}
// A click anywhere on the page: outside the pop-overs and their buttons (which toggle them), it closes
// the open one.
function memPopClick(ev) {
  const t = ev.target;
  if (memPop && !(t && t.closest && t.closest("#mem-top, #mem-key, #mem-note, #mem-about, #mem-swap, #swap"))) setMemPop(null);
}
// Esc, while one is open: closes it, the keyboard back on its button.
function memPopKey(ev) {
  if (ev.key !== "Escape" || !memPop) return;
  const btn = POPS[memPop][0];
  setMemPop(null);
  $(btn).focus();
}
// A process (or a part of swap by whom) in a pop-over: its name, its size as shown.
function procRow(name, shown) { return kids(el("div", null, "proc"), el("span", name), el("span", shown, "mono")); }
// One part of the key: its swatch (CSS), its name (the end a wrapped key drops), its figure.
function keyItem({ k, name, end, shown }) {
  return kids(el("span", null, "k-" + k), document.createTextNode(name), end ? el("span", end, "end") : null,
    document.createTextNode(" " + shown));
}
// The memory card: used/total by its label, memory used, its bar (by whom); under it the swap pill (swap's figures), the key.
function drawMem(s) {
  const m = s.memory, used = m.total_kb ? 100 - m.avail_pct : 0;
  $("mem").classList.toggle("high", m.warn);  // its own class: "warn" is the notes' amber style
  $("mem-pct").textContent = m.total_kb ? Math.round(used) + "% used" : "unknown";
  $("mem-used").style.width = Math.max(0, Math.min(100, used)) + "%";
  const uv = useView(s);  // unknown: the used part one shade (you)
  for (const { k, kb } of uv || [{ k: "you", kb: 1 }, { k: "users", kb: 0 }, { k: "sys", kb: 0 }]) $("mem-" + k).style.flexGrow = String(kb);
  $("mem-key").hidden = !uv;
  $("mem-key").replaceChildren(...(uv || []).map(keyItem), ...(uv ? [el("span", null, "chev")] : []));
  const sv = swapView(m), su = swapUse(s, sv), w = $("swap");  // a pop-over (su): the pill a button with its arrow
  w.hidden = !sv;
  w.disabled = !su;
  if (sv) { w.replaceChildren(document.createTextNode(sv.pill), ...(su ? [el("span", null, "chev")] : [])); w.classList.toggle("hi", sv.hi); }
  if (su) {
    $("swap-who").replaceChildren(...su.who.map((p) => procRow(p.name, p.shown)));
    $("swap-top").replaceChildren(...(su.mine.length ? su.mine.map((p) => procRow(p.name, size(p.swap_kb))) : [el("div", "None of yours is in swap.", "proc none")]));
  }
  if (!su && memPop === "swap") setMemPop(null);  // its pill plain again: closed (aria-expanded back to false)
  fitKey(); placePops();  // the key's width, then the open pop-over under its button
  $("mem-gate").style.left = startLimit() + "%";  // the start limit
  $("mem-det").replaceChildren(document.createTextNode(m.total_kb ? pair(m.total_kb - m.avail_kb, m.total_kb) : ""));
}
function render() { keepFocus(draw); }
function draw() {
  const s = S;
  $("me").textContent = s.login.split("@")[0];  // the name only; the whole login on hover
  $("me").title = s.login;
  $("host").textContent = hostLine(s, location.hostname);
  $("upd").textContent = "Updated " + stamp(new Date(s.time * 1000));
  drawMem(s);

  const warn = [];
  if (s.tmux_error) warn.push(s.tmux_error + ". What runs is not known; nothing is changed until tmux answers.");
  else if (!s.server) warn.push("No tmux server is running.");
  if (s.unknown_files) warn.push(`${s.unknown_files} session file(s) in a format asctl does not know.`);
  $("banner").hidden = !warn.length;
  $("banner").textContent = warn.join(" ");
  // after a reboot, no setup, linger off, a watcher that stopped: each only while it is so
  const notes = [], name = (id) => (s.favorites.find((e) => e.id4 === id) || {}).name || id;
  // asctl boot's list, less any favorite on by now (by hand) or gone
  const back = (s.boot ? s.boot.todo : []).filter((id) => s.favorites.some((e) => e.id4 === id && !isOn(e)));
  if (back.length) notes.push(el("div", `Bringing back ${back.length} favorite${back.length === 1 ? "" : "s"} ` +
                                        `(${back.map(name).join(", ")}), one at a time.`, "notice info"));
  for (const [t, c] of setupNotes(s)) notes.push(el("div", t, c));
  const nsig = notes.map((x) => x.className + x.textContent).join("|");
  if ($("notes").dataset.sig !== nsig) { $("notes").replaceChildren(...notes); $("notes").dataset.sig = nsig; }

  // settings: an open sheet's controls are made once and then only updated (they keep a tap and the focus)
  syncSettings();

  // chips
  const n = counts(s.favorites);
  $("chips").replaceChildren(...[["all", "All"], ["on", "On"], ["off", "Off"]].map(([k, t]) => {
    const c = kids(el("button", t, "chip"), el("span", n[k], "n"));
    c.type = "button";
    c.dataset.fk = "chip:" + k;
    c.setAttribute("aria-pressed", String(filter === k));
    c.addEventListener("click", () => { filter = k; render(); });
    return c;
  }));

  // sessions
  const groups = { attention: [], on: [], off: [] };
  for (const e of s.favorites) if (shown(e)) groups[look(e).group].push(favRow(e));
  const parts = [...section("Needs attention", "red", groups.attention), ...section("On", "", groups.on, onUse(s.favorites)),
                 ...section("Off", "grey", groups.off)];
  if (!s.favorites.length) parts.push(el("div", "No favorites yet: open a running claude or a past conversation below and favorite it.", "none"));
  else if (!parts.length) parts.push(el("div", "None.", "none"));
  const act = s.active.map((x) => {
    const [label, dot] = STATUS[x.status] || STATUS.unknown;
    return rowEl("active:" + x.pid, () => openSheet("active", x.pid), x.duplicate ? "bad" : dot, x.name || "Unnamed claude", "",
      tilde(x.cwd) + (x.tmux ? " · tmux " + x.tmux : " · not in tmux"),
      [el("span", x.duplicate ? "Duplicate" : label, "st " + (x.duplicate ? "bad" : dot))], "", "");
  });
  parts.push(...section("Running, not favorited", "grey", act));
  $("lists").replaceChildren(...parts);
  sweepRows("fav:", "active:");

  // this user's biggest in RAM, in the memory card (its key opens them): names and sizes only
  $("top").replaceChildren(...s.top.mine.map((p) => procRow(p.name, size(p.mem_kb))));

  if (sheetOf) renderSheet();
}

function renderPast() { keepFocus(drawPast); }
function drawPast() {
  $("past").replaceChildren(...past.map((c) => rowEl("past:" + c.session_id, () => openSheet("past", c.session_id), "blank", c.title || "Untitled", "",
    c.cwd ? tilde(c.cwd) : "Folder not known", [el("span", ago(c.mtime))], "", "")));
  sweepRows("past:");
}

// --- our own confirm and prompt ---------------------------------------------------------------
// The browser's own confirm and prompt boxes look like another site's and name it in their title. This
// card resolves true/false for a question, or the text/null with input: {value, check(v) -> error}.
function ask({ title, text = "", ok = "OK", danger = false, input = null }) {
  if (ask.cancel) ask.cancel();
  return new Promise((done) => {
    const inp = $("dlg-in"), okb = $("dlg-ok"), nob = $("dlg-no"), err = $("dlg-err");
    $("dlg-t").textContent = title;
    $("dlg-m").textContent = text;
    $("dlg-m").hidden = !text;
    okb.textContent = ok;
    okb.className = "btn " + (danger ? "dz" : "p");
    inp.hidden = !input;
    if (input) { inp.value = input.value || ""; inp.setAttribute("aria-label", title); }
    const check = () => {
      const why = input ? input.check(inp.value) : "";
      err.textContent = why || "";
      okb.disabled = !!why;
      return !why;
    };
    check();
    const prev = document.activeElement;
    // everything else out of reach (the sheet too); put back as it was
    const outside = [...document.body.children].filter((c) => c.id !== "dscrim" && c.id !== "toast");
    const was = outside.map((c) => c.inert);
    for (const c of outside) c.inert = true;
    $("dscrim").hidden = false;
    const finish = (v) => {
      $("dscrim").hidden = true;
      outside.forEach((c, i) => { c.inert = was[i]; });
      document.removeEventListener("keydown", key, true);
      okb.onclick = nob.onclick = inp.oninput = $("dscrim").onclick = null;
      ask.cancel = null;
      if (prev && prev.isConnected) prev.focus({ preventScroll: true });
      done(v);
    };
    const no = () => finish(input ? null : false);
    // a second tap of the one that opened it (Turn off, then Force off at the same spot) is not a yes
    const opened = performance.now();
    const yes = () => { if (performance.now() - opened > 400 && check()) finish(input ? inp.value : true); };
    const key = (ev) => {
      if (ev.key === "Escape") { ev.preventDefault(); ev.stopPropagation(); no(); }
      else if (ev.key === "Enter" && ev.target === inp) { ev.preventDefault(); yes(); }
    };
    document.addEventListener("keydown", key, true);  // before the sheet's Escape
    okb.onclick = yes;
    nob.onclick = no;
    inp.oninput = check;
    $("dscrim").onclick = (ev) => { if (ev.target === $("dscrim")) no(); };
    ask.cancel = no;
    // a risky OK never has the focus first: Enter or a stray tap must not confirm it
    (input ? inp : danger ? nob : okb).focus();
  });
}

// --- talking to the server -------------------------------------------------------------------
function toast(text) {
  const t = $("toast");
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { t.hidden = true; }, 5000);
}

// Settings: the start limit, % used, LIMITS (asc/memory.py's); a state without one says the default
const LIMITS = [60, 65, 70, 75, 80, 85], LIMIT_DEFAULT = 80;
function startLimit() {
  const v = S && S.settings && S.settings.start_limit;
  return LIMITS.includes(v) ? v : LIMIT_DEFAULT;
}
let limDrag = false;  // a drag (or a key) moved the slider and its change is not sent yet: the state leaves it be
function limitRow() {
  const pos = (x) => (x - LIMITS[0]) / (LIMITS[LIMITS.length - 1] - LIMITS[0]) * 100 + "%";
  const inp = el("input");
  inp.type = "range"; inp.id = "lim"; inp.min = String(LIMITS[0]); inp.max = String(LIMITS[LIMITS.length - 1]); inp.step = "5";
  inp.setAttribute("aria-label", "Start limit, % of memory used");
  const out = el("span", "", "v"), lbls = el("div", null, "lbls"), tks = el("div", null, "tks");
  for (const x of LIMITS) {
    const s = kids(el("span", String(x)), x === LIMIT_DEFAULT ? el("em", "default") : null);
    s.dataset.v = String(x); s.style.left = pos(x); lbls.append(s);
    const t = el("i", null, "tk"); t.style.left = pos(x); tks.append(t);
  }
  inp.addEventListener("input", () => { limDrag = true; limShow(); });
  inp.addEventListener("change", async () => {
    limDrag = false;
    const pct = Number(inp.value);
    if (pct !== startLimit()) await act({ action: "start_limit", id: "start_limit", pct });  // its redraw: what is saved
    // disabled while it ran, which dropped the focus: back to it (a keyboard's next arrow press)
    if (inp.isConnected && document.activeElement === document.body) inp.focus({ preventScroll: true });
  });
  return kids(el("div", null, "lim"), kids(el("div", null, "head"), el("span", "Start limit", "t"), out),
    el("div", "Sessions start only while memory used is under this (the orange mark).", "d"),
    kids(el("div", null, "sl"), tks, inp), lbls);
}
// the slider's figure, its label in bold, and what a screen reader says, from its value
function limShow() {
  const inp = $("lim");
  if (!inp) return;
  const v = Number(inp.value);
  inp.setAttribute("aria-valuetext", v + "%" + (v === LIMIT_DEFAULT ? " (default)" : ""));
  inp.closest(".lim").querySelector(".v").textContent = v + "%";
  for (const s of inp.closest(".lim").querySelectorAll(".lbls span")) s.classList.toggle("on", s.dataset.v === String(v));
}
// Keep conversations: Claude Code's cleanupPeriodDays (asctl retention). The state's keep: the
// period that applies, where from, and the user's and the managed settings' own (null: not set);
// null: not known. A chip sets the user's; a lower period that applies asks first, saying what
// Claude Code's next cleanup deletes (asctl retention --dry-run).
const KEEP_DEFAULT = 30;
const KEEPS = [[30, "30"], [90, "90"], [180, "180"], [365, "1 year"], [3650, "10 years"]];
function keepOf(yours, managed) {  // the period that applies (asc/cli.py's keep_of)
  const got = [yours, managed].filter((x) => x !== null && x !== undefined);
  return got.length ? Math.max(...got) : KEEP_DEFAULT;
}
function keepText(k) {
  if (!k) return "Claude Code's settings (yours or the managed ones) can't be read, or hold a value it refuses: " +
    "its cleanup is paused until they are fixed by hand.";
  const why = k.where === "managed settings"
    ? `Managed settings keep ${k.days} days` + (k.yours !== null ? `; yours (${k.yours}) applies only when longer.` : ".")
    : k.where === "your settings" ? "Set in your settings (cleanupPeriodDays)." : "Claude Code's default (cleanupPeriodDays not set).";
  return "Claude Code deletes a conversation not used for this long, and its other old files. " + why;
}
function keepRow() {
  const r = kids(el("div", null, "keep"), kids(el("div", null, "head"), el("span", "Keep conversations", "t"), el("span", "", "v")),
    el("div", "", "d"), el("div", null, "chips"));
  r.id = "keep";
  return r;
}
// the row from the state, in place: its chips made again only when they change (a focused one keeps it)
function keepShow() {
  const r = $("keep");
  if (!r) return;
  const k = S && S.keep, mine = k ? (k.yours !== null ? k.yours : KEEP_DEFAULT) : null;
  r.querySelector(".v").textContent = k ? `${k.days} days` : "Can't tell";
  r.querySelector(".d").textContent = keepText(k);
  const list = KEEPS.slice();
  if (mine !== null && !list.some(([v]) => v === mine)) list.push([mine, String(mine)]);  // set by hand
  list.sort((a, b) => a[0] - b[0]);
  const box = r.querySelector(".chips"), sig = JSON.stringify([list, mine]);
  if (box.dataset.sig !== sig) {
    const had = box.contains(document.activeElement) ? document.activeElement.dataset.v : null;
    box.dataset.sig = sig;
    box.replaceChildren(...list.map(([v, t]) => {
      const c = kids(el("button", t, "chip"), v === KEEP_DEFAULT ? el("span", "default", "n") : null);
      c.type = "button";
      c.dataset.v = String(v);
      c.setAttribute("aria-label", `Keep conversations ${v} days` + (v === KEEP_DEFAULT ? " (default)" : ""));
      c.setAttribute("aria-pressed", String(v === mine));
      c.addEventListener("click", () => keepPick(v === KEEP_DEFAULT ? "default" : v));
      return c;
    }));
    const back = had && box.querySelector(`[data-v="${had}"]`);
    if (back) back.focus({ preventScroll: true });
  }
  for (const c of box.children) c.disabled = !k || pending.has("retention");
}
async function keepPick(days) {
  const k = S && S.keep;
  if (!k || pending.has("retention")) return;
  const yours = days === "default" ? null : days;
  if ((k.yours !== null ? k.yours : KEEP_DEFAULT) === (yours !== null ? yours : KEEP_DEFAULT)) return;  // pressed already
  const now = keepOf(yours, k.managed), body = { action: "retention", id: "retention", days };
  if (now >= k.days) return act(body);
  pending.add("retention");
  syncSettings();
  let j;
  try { j = await post({ ...body, dry_run: true }); } finally { pending.delete("retention"); syncSettings(); }
  if (!j.ok) return toast("Refused: " + (j.error || "unknown error"));
  if (await ask({ title: `Keep conversations ${now} days?`, text: j.out || "", ok: `Keep ${now} days`, danger: true }))
    return act({ ...body, yes: true });
}
function settingsSheet() {
  const out = [el("h2", "Settings"), kids(el("div", null, "opts"), limitRow(),
    opt("Restart after an out-of-memory kill", "Favorites only. At most every 10 min, 30 if killed again.",
      sw(false, "Restart after an out-of-memory kill", () => autoRestart(!(S.settings && S.settings.auto_restart)))),
    keepRow())];
  // which code this dashboard runs: asc/VERSION and its release (asctl --version says the same)
  if (S && typeof S.version === "string" && S.version) out.push(el("p", "asctl " + S.version, "ver"));
  return out;
}
// an open Settings sheet follows the state in place (drawn once: a drag or the focus stays)
function syncSettings() {
  if (!sheetOf || sheetOf.kind !== "settings") return;
  const b = $("sheet").querySelector("[role=switch]");
  if (b) {
    b.setAttribute("aria-checked", String(!!(S && S.settings && S.settings.auto_restart)));
    b.disabled = pending.has("auto_restart");
  }
  const inp = $("lim");
  if (inp) {
    inp.disabled = pending.has("start_limit");
    if (!limDrag && !pending.has("start_limit")) inp.value = String(startLimit());
    limShow();
  }
  keepShow();
}

// One action; returns {ok, out|error}. Off refused as busy, and On or New session refused for
// memory, offer the forced one after a confirm (never automatic).
// the action's answer only: {ok, out|error} (act says it, and draws the page again)
async function post(body) {
  try {
    const r = await fetch("api/action", {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Asctl-Token": token },
      body: JSON.stringify(body),
    });
    return await r.json().catch(() => ({ ok: false, error: "HTTP " + r.status }));
  } catch (e) {
    return { ok: false, error: "the dashboard did not answer (" + e.message + ")" };
  }
}
async function act(body) {
  const id = body.id || body.ref || body.path;
  pending.add(id);
  if (sheetOf) renderSheet();  // every control of this session off until the answer
  let j = await post(body);
  if (!j.ok && body.action === "off" && !body.force && /busy/.test(j.error || "") &&
      await ask({ title: `${body.tmux} is busy`, text: j.error + "\n\nForce it off anyway? Everything in it ends.",
                  ok: "Force off", danger: true })) {
    return act({ ...body, force: true });
  }
  if (!j.ok && ["on", "new", "restart"].includes(body.action) && !body.force_memory && /^memory:/.test(j.error || "") &&
      await ask({ title: "Memory is short", text: `${j.error}\n\nStart ${body.tmux || "it"} anyway? earlyoom may then end other sessions.`,
                  ok: "Start anyway", danger: true })) {
    return act({ ...body, force_memory: true });
  }
  pending.delete(id);
  toast(j.ok ? (j.out || "Done.") : "Refused: " + (j.error || "unknown error"));
  await refresh();
  if (sheetOf) renderSheet();  // also when the state did not change
  return j;
}

async function refresh() {
  const rf = $("rf");
  rf.classList.add("spin");
  let fresh = null;
  try {
    const r = await fetch("api/state", { cache: "no-store" });
    if (r.ok) fresh = await r.json();
  } catch (e) { /* the network: the next tick tries again; the triangle tells after STALE_MS */ }
  rf.classList.remove("spin");
  if (fresh) {
    S = fresh;
    lastOk = Date.now();
    lastOkTime = new Date();
    render();  // outside the try: a bug here shows in the console, never as "not updating"
    if (sheetOf && sheetOf.kind === "fav" && S.events_v !== histV) loadHist(sheetOf.key);  // only when the log changed
    followRelease();
  }
  staleCheck();
}

// A new release installed: the server came back with it (asc/dash.py), so the state says another
// version than this page's. The page loads again, once: only while no sheet, question or action
// is open and nothing is in the search box (a name or search typed, an answer awaited would be
// lost; the next update tries again), and only once the page answers (a server that fails to
// start leaves this page as it is, its triangle saying so). Once per version (sessionStorage;
// without it, one server answers, so no loop). Gives a promise: whether it loads again.
let reloading = false;
function searching() { const q = $("q"); return !!q && typeof q.value === "string" && q.value !== ""; }
async function followRelease() {
  const v = S && S.version;
  if (reloading || !pageVer || typeof v !== "string" || !v || v === pageVer || sheetOf || pending.size || ask.cancel || searching()) return false;
  try { if (sessionStorage.getItem("asc-reloaded") === v) return false; } catch (e) { /* no storage */ }
  reloading = true;
  try {
    const r = await fetch(location.href, { cache: "no-store" });
    if (!r.ok) return false;
    try { sessionStorage.setItem("asc-reloaded", v); } catch (e) { /* no storage */ }
    location.reload();
    return true;
  } catch (e) {
    return false;  // the network: the next update tries again
  } finally {
    reloading = false;
  }
}

// The auto-restart setting (its own function: draw() has an act of its own, the active rows).
async function autoRestart(on) {
  await act({ action: "auto_restart", id: "auto_restart", on });
  // the switch was disabled while it ran, which dropped the focus: back to it once enabled again
  const b = $("sheet").querySelector("[role=switch]");
  setTimeout(() => { if (b && document.activeElement === document.body) b.focus({ preventScroll: true }); });
}

// A favorite's events for its open sheet (asctl keeps its last 200: one request has them all).
async function loadHist(id4) {
  const v = S ? S.events_v : null;
  let got = null;
  try {
    const r = await fetch("api/events?id=" + encodeURIComponent(id4), { cache: "no-store" });
    if (r.ok) got = (await r.json()).events;
  } catch (e) { /* the network: the next refresh tries again */ }
  if (!Array.isArray(got) || !sheetOf || sheetOf.kind !== "fav" || sheetOf.key !== id4) return;
  hist.set(id4, got);
  histV = v;
  renderSheet();
}

async function loadPast() {
  let got = null;
  try {
    const r = await fetch("api/past?q=" + encodeURIComponent($("q").value), { cache: "no-store" });
    if (r.ok) got = (await r.json()).past;
  } catch (e) { /* the network: tried again on the next search */ }
  if (got) { past = got; renderPast(); }
}

function staleCheck() {
  const stale = document.visibilityState === "visible" && Date.now() - lastOk > STALE_MS;
  $("nup").hidden = !stale;
  if (!stale) { $("stale").hidden = true; $("nup").setAttribute("aria-expanded", "false"); }
}
$("newbtn").addEventListener("click", () => openSheet("new", "new"));
window.addEventListener("resize", () => { fitKey(); placePops(); });
document.addEventListener("click", memPopClick);
document.addEventListener("keydown", memPopKey);
$("mem-about").addEventListener("click", () => toggleMemPop("note"));
$("mem-key").addEventListener("click", () => toggleMemPop("top"));
$("swap").addEventListener("click", () => toggleMemPop("swap"));
$("nup").addEventListener("click", () => {
  const open = $("stale").hidden;
  $("stale").hidden = !open;
  $("nup").setAttribute("aria-expanded", String(open));
  $("stale").textContent = "Not updating since " + (lastOkTime ? hms(lastOkTime) : "the page opened") +
    " (the dashboard is down, or the login expired). The list shows the last data.";
});

// --- the details sheet -----------------------------------------------------------------------
function sw(checked, label, onClick, off) {
  const b = el("button", null, "switch");
  b.disabled = !!off;
  b.type = "button";
  b.setAttribute("role", "switch");
  b.setAttribute("aria-checked", String(checked));
  b.setAttribute("aria-label", label);
  b.addEventListener("click", async () => { b.disabled = true; await onClick(); b.disabled = false; });
  return b;
}
function opt(title, desc, control, icon) {  // an icon before the title: the one its tag on a row shows
  const t = icon ? kids(el("div", null, "t ico"), icon, el("span", title)) : el("div", title, "t");
  return kids(el("div", null, "opt"), kids(el("div"), t, desc ? el("div", desc, "d") : null), control);
}
function btn(text, cls, onClick, off) {
  const b = el("button", text, "btn " + (cls || ""));
  b.disabled = !!off;
  b.type = "button";
  b.addEventListener("click", async () => { b.disabled = true; try { await onClick(); } finally { b.disabled = false; } });
  return b;
}
function powerIcon() {
  const ns = "http://www.w3.org/2000/svg", s = document.createElementNS(ns, "svg");
  s.setAttribute("viewBox", "0 0 24 24");
  s.setAttribute("aria-hidden", "true");
  for (const d of ["M12 3.5v8", "M6.6 7.4a7.5 7.5 0 1 0 10.8 0"]) {
    const p = document.createElementNS(ns, "path");
    p.setAttribute("d", d);
    s.append(p);
  }
  return s;
}
// a heartbeat: resurrect (a reboot brings it back to life); a favorite's tag on its row and its sheet's Resurrect
function pulseIcon() {
  const ns = "http://www.w3.org/2000/svg", s = document.createElementNS(ns, "svg"), p = document.createElementNS(ns, "path");
  s.setAttribute("viewBox", "0 0 24 24");
  s.setAttribute("aria-hidden", "true");
  p.setAttribute("d", "M1 12h5l3-9 6 18 3-9h5");
  s.append(p);
  return s;
}
function kv(pairs) {
  const d = el("dl", null, "kv");
  for (const [k, v] of pairs) {
    if (v === undefined || v === null || v === "") continue;
    const dd = el("dd", v, k === "tmux" || k === "Session id" || k === "Launcher" ? "mono" : "");
    dd.dataset.k = k;
    d.append(el("dt", k), dd);
  }
  return d;
}

// Under the heading: whose sessions, on which machine ("<account>@<host>"); the host
// alone from a server that does not send its account (1.7.0 and before), or a blank one.
function hostLine(s, host) {
  return (typeof s.account === "string" && s.account ? s.account + "@" : "") + host;
}

// No setup, linger off, a watcher that stopped, dash.json's old "name", Claude Code logged out:
// each a note ([text, class]) only while it is so.
function setupNotes(s) {
  const n = [];
  if (s.logout && typeof s.logout.since === "number" && Array.isArray(s.logout.claudes) && s.logout.claudes.length)
    n.push([`Claude Code's login expired ${expiredAt(s.logout.since, s.time)}: Remote Control dropped in ${someNames(s.logout.claudes)}. `
      + "Run /login in any one; they all reconnect.", "notice"]);
  if (s.old_name === true)
    n.push(["dash.json's \"name\" is no longer used: the app is named after the machine (\"show_user\": true adds your account). Remove it.", "notice"]);
  if (s.setup === false) n.push(["Not set up: favorites won't come back after a reboot. Run asctl setup.", "notice"]);
  else if (s.setup && !s.watch_at) n.push(["The watcher has not run yet: ended claudes go unnoticed. Check asctl-watch.timer.", "notice"]);
  else if (s.setup && s.time - s.watch_at > WATCH_LATE_S)
    n.push([`Watcher stopped ${Math.round((s.time - s.watch_at) / 60)} min ago: ended claudes go unnoticed. Check asctl-watch.timer.`, "notice"]);
  if (s.setup && s.linger === false)
    n.push(["Linger is off: after a reboot, favorites come back only once you log in. Run asctl setup again to turn it on.", "notice"]);
  return n;
}
// Up to three claudes by name ("a", "a and b", "a, b and c"); more: the first two "and N more"
function someNames(cs) {
  const n = cs.map((c) => (c && typeof c.name === "string" && c.name) || "a claude");
  if (n.length > 3) return `${n[0]}, ${n[1]} and ${n.length - 2} more`;
  return n.length === 1 ? n[0] : n.slice(0, -1).join(", ") + " and " + n[n.length - 1];
}
// "at 13:09" on the server's day (now: its time), else "on 23 Dec, 13:09"
function expiredAt(t, now) {
  const d = new Date(t * 1000), n = new Date(now * 1000);
  return (d.toDateString() === n.toDateString() ? "at " : "on " + dayMonth(t) + ", ") + hm(d);
}

// --- a favorite's history in its sheet: in words, with no pids, session ids or whole paths ---
const EV_KIND = { on: "Turned on", off: "Turned off", restart: "Restarted", restarted: "Restarted after an out-of-memory kill",
  ended: "Claude ended", refused: "Refused", failed: "Failed", followed: "Followed", rename: "Renamed", resurrect: "Resurrect",
  rc: "Remote control", fav: "Favorited", mode: "Permissions", waiting: "Waiting", duplicate: "Two claudes", setting: "Setting",
  new: "Created", trusted: "Folder trusted", untrusted: "Waiting for trust", mcp: "MCP server not used",
  prompt: "Waiting at a prompt", cwd: "Folder changed", closed: "Tmux session closed (not by asctl)", launcher: "Launcher changed" };
const EV_BY = { cli: "asctl", page: "page", watch: "watcher", boot: "boot" };
const UUID_G = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
function evLabel(x) {
  const t = x.text || "";
  if (x.kind === "resurrect" || x.kind === "rc") {
    const m = t.match(/: (?:rc|resurrect) (on|off)\b/);
    return EV_KIND[x.kind] + (m ? " " + m[1] : "");
  }
  if (x.kind === "followed") return /moved to /.test(t) ? "Folder moved" : "New conversation";
  if (x.kind === "off" && /^its claude was ended in its pane\b/.test(t)) return "Ended by you";
  if (x.kind === "rename") {
    const m = t.match(/^renamed(?: to|:) ([a-z0-9-]+?)(?:-\d{4})?(?:[;,. ]|$)/);
    return "Renamed" + (m ? " to " + m[1] : "");
  }
  if (x.kind === "mcp") {
    const m = t.match(/ MCP (servers?) (.+?) of /);
    return m ? `MCP ${m[1]} ${m[2]} not used` : EV_KIND.mcp;
  }
  return EV_KIND[x.kind] || x.kind;
}
// The why of a refusal, a failure or a wait, short: its prefixes (on:, boot:, NAME-ID:) and
// pids, session ids, tmux commands and the home folder taken out.
function evDetail(x) {
  let t = x.text || "";
  if (x.kind === "cwd") {
    const m = t.match(/: folder (.+?) \(was /);
    return m ? "Now " + tilde(m[1]) : "";
  }
  if (x.kind === "launcher") {
    const m = t.match(/: launcher (.+?) \(was /);
    return !m ? "" : m[1] === "none" ? "Now claude itself" : "Now " + tilde(m[1]);
  }
  if (x.kind === "followed") {
    const m = t.match(/moved to (.+?) \(was /);
    if (m) return "Now " + tilde(m[1]);
    return /chose it at start/.test(t) ? "Claude started in another conversation" : "A branch, a rewind, /clear or /resume inside claude";
  }
  const named = x.kind === "rc" && !/: rc (on|off)\b/.test(t);  // its name not sent to claude.ai, and why
  if (!named && !["refused", "failed", "waiting", "ended", "restarted", "duplicate", "mode", "prompt"].includes(x.kind)) return "";
  if (x.kind === "ended") t = t.split(";")[0].replace(/^claude ended, /, "");
  t = t.replace(/^(?:(?:boot|watch|on|off|rename|rc|resurrect|mode|forget|restart|fav|new|note|cwd|launcher|start again after exit \d+)(?: [\w.-]+)?: |[a-z0-9][a-z0-9-]*-\d{4}: )+/, "");
  t = t.replace(/^\d{4} is being started or stopped by another asctl; try again$/, "busy with another start or stop");
  t = t.replace(/ \(see: [^)]*\)/g, "").replace(/ \((?:pids? )?[\d, ]{3,}\)/g, "").replace(/\bclaude \d{3,}\b/g, "claude")
       .replace(UUID_G, "…");
  if (S && S.home) t = t.split(S.home + "/").join("~/");
  t = t.charAt(0).toUpperCase() + t.slice(1);
  return t.length > 160 ? t.slice(0, 159) + "…" : t;
}
function evDay(t) {
  const w = when(t);
  if (w.startsWith("today ")) return "Today";
  if (w.startsWith("yesterday ")) return "Yesterday";
  return new Date(t * 1000).toLocaleDateString([], { weekday: "short", day: "numeric", month: "short" });
}
// One line per run of the same event (a start retried and refused 8 times: "Refused ×8").
function evFold(evs) {
  const out = [];
  for (const x of evs) {
    const g = out[out.length - 1], key = x.kind + "|" + x.by + "|" + evLabel(x) + "|" + evDetail(x);
    if (g && g.key === key) { g.n++; g.first = x.t; } else out.push({ key, x, n: 1, first: x.t });
  }
  return out;
}
function historyBlock(e) {
  const evs = hist.get(e.id4);
  if (!evs) return [];  // not loaded yet: it comes with the next answer
  const lab = el("span", "HISTORY", "lab");
  if (evs.length) lab.append(el("span", " · " + evs.length, "n"));
  const box = el("div", null, "hist");
  if (!evs.length) box.append(el("div", "Nothing logged for it yet.", "none"));
  const groups = evFold(evs), open = histOpen.get(e.id4) || 0, n = open || HIST_FIRST;
  let day = "";
  for (const g of groups.slice(0, n)) {
    const d = evDay(g.x.t);
    if (d !== day) { box.append(el("div", d, "day")); day = d; }
    const bad = g.x.kind === "failed" || g.x.kind === "ended", warn = g.x.kind === "refused" || g.x.kind === "waiting";
    const k = el("div", evLabel(g.x) + (g.n > 1 ? " ×" + g.n : ""), "k" + (bad ? " bad" : warn ? " wait" : ""));
    k.append(el("small", " · " + (EV_BY[g.x.by] || g.x.by)));
    const det = [evDetail(g.x), g.n > 1 ? "from " + hm(new Date(g.first * 1000)) : ""].filter(Boolean).join(" · ");
    const row = kids(el("div", null, "ev"), el("span", hm(new Date(g.x.t * 1000)), "w"), k, det ? el("div", det, "d") : null);
    row.title = full(g.x.t);
    box.append(row);
  }
  const more = (text, to) => {
    const b = el("button", text, "all");
    b.type = "button";
    b.addEventListener("click", () => { if (to) histOpen.set(e.id4, to); else histOpen.delete(e.id4); renderSheet(); });
    return b;
  };
  if (groups.length > n) box.append(more(`Show more (${groups.length - n} left)`, open ? n + HIST_PAGE : HIST_PAGE));
  if (open) box.append(more("Show less", 0));
  return [lab, box];
}

function favSheet(e) {
  // an action of asctl's runs on it (e.mark): every control waits, as for this page's own
  const l = look(e), ref = { id: e.id4, tmux: e.tmux }, on = isOn(e), wait = pending.has(e.id4) || !!MARK[e.mark];
  const out = [el("h2", e.name), el("div", "#" + e.id4 + " · " + tilde(e.cwd), "s2 mono")];
  // the two actions used most: power (lime on, red off) and rc (colored as rcState)
  // rc shows the live state of a running claude (a tap on amber tries again), else the setting
  const rs = rcState(e), rcOn = rs === "live" || rs === "set";
  // not on (off, at a prompt, its claude ended, tmux not answering): only the setting for its next
  // start, never typed into a claude (next_start: asctl rc --next-start)
  const rcb = btn("rc", "rcb " + rs, () => act({ action: "rc", on: !rcOn, ...(on ? {} : { next_start: true }), ...ref }), wait);
  rcb.setAttribute("aria-pressed", String(rcOn));
  rcb.setAttribute("aria-label", (RC_SAYS[rs] || "Remote control off") + (rcOn ? ": turn it off" : on ? ": turn it on" : ": turn it on from its next start"));
  rcb.title = RC_SAYS[rs] || (on ? "Remote control off" : "Remote control off: a tap turns it on from its next start");
  // its claude outside its tmux session: Off reaches only a background session (Claude Code's
  // own stop), and only when idle; Restart in tmux moves any idle one in
  const o = e.outside, bg = o && o.how === "background";
  // its claude at a prompt of Claude Code's (trust, or another): its tmux session is up, so the power button turns it off
  const trust = e.state === "waiting for trust", waiting = trust || e.state === "waiting at a prompt";
  // its claude ended, its tmux session up: the power button closes that session; two or more
  // claudes holding its conversation: no power button (Off would end only the one in tmux)
  const ended = /^(ended by a signal|tmux up)/.test(e.state || ""), dup = e.state === "duplicate";
  const up = on || waiting || ended;
  const unknown = e.state === "unknown";  // tmux did not answer: neither on nor off is known
  const pwb = btn("", "pw " + (up ? "on" : "off"), async () => {
    if (up) {
      if (!await ask({ title: `Turn ${e.tmux} off?`, ok: "Turn off", danger: true,
        text: trust ? "Its claude, still at the trust prompt, closes. Nothing is trusted."
            : waiting ? "Its claude, still at Claude Code's prompt, closes. Nothing is answered."
            : ended ? "Its tmux session closes (its claude already ended there)."
            : bg ? "Its background session stops (claude stop). The conversation is kept." : "What runs in its tmux session ends." })) return;
      await act({ action: "off", ...ref });
    } else {
      await act({ action: "on", ...ref });
    }
  }, wait || unknown || dup || (o && !(bg && !o.busy)) || (!up && e.gone));
  pwb.append(powerIcon());
  pwb.setAttribute("aria-label", unknown ? "Unknown: tmux did not answer" : up ? "On: turn it off" : "Off: turn it on");
  pwb.title = unknown ? "tmux did not answer: whether it runs is not known"
    : !up && e.gone ? "Its conversation is gone: start a new one, or forget it"
    : dup ? "Two or more claudes hold its conversation: restart it in tmux, or end them where they run"
    : o && !(bg && !o.busy) ? "Runs outside its tmux session: restart it in tmux, or end it there" : up ? "Turn off" : "Turn on";
  out.push(kids(el("div", null, "btns"), pwb, rcb));  // the power button tells on or off
  if (l.why || l.sheetWhy) out.push(el("div", l.why || l.sheetWhy, "warn " + (l.dot === "bad" ? "bad" : "")));
  if (!up && e.gone) out.push(kids(el("div", GONE, "warn bad"), btn("Start a new conversation", "", async () => {
    if (!await ask({ title: `Start a new conversation in ${e.tmux}?`, ok: "Start new",
      text: `The old conversation cannot be brought back. Its name, folder, rc and resurrect stay; claude starts empty on the same session id (asctl on ${e.id4} --new).` })) return;
    await act({ action: "on", new: true, ...ref });
  }, wait)));
  else if (deleteSoon(e) !== null) out.push(el("div", soonText(e), "warn"));
  if (e.launcher && e.launcher_why) out.push(el("div", launcherText(e), "warn bad"));
  if (trust) out.push(kids(el("div", null, "acts"), btn("Trust folder", "danger", () => trustFolder(e), wait)));
  if (o && o.busy) out.push(el("div", "Restart in tmux once it is idle: " + o.busy.replace(/^its claude is /, "it is ") + ".", "warn"));
  if (o && !o.busy) out.push(kids(el("div", null, "acts"), btn("Restart in tmux", "p", async () => {
    if (!await ask({ title: `Restart ${e.tmux} in tmux?`, ok: "Restart in tmux",
      text: `Its claude in ${o.text} ends, and starts again in tmux session ${e.tmux}, on the same conversation.`
            + (bg ? "" : " Anything typed there and not sent is lost.") })) return;
    await act({ action: "restart", expect: "outside", ...ref });
  }, wait)));
  out.push(...restartActs(e, ref, ended, dup, wait));
  if (on && e.busy) out.push(el("div", "Busy: " + e.busy + ". Off asks before forcing it.", "warn"));

  out.push(el("span", "SETTINGS", "lab"));
  // Permissions follow claude: a start uses the mode the conversation last ran in (asc/cli.py)
  // the mode it runs in (a start keeps it); the next start's only where it differs (a claude
  // started in another mode that has not written its own yet)
  const next = MODE[e.mode_next] || e.mode_next, cur = MODE[e.mode_used] || next;
  const perm = cur + (e.mode_used && cur !== next ? " · next start " + next : "");
  out.push(kids(el("div", null, "opts"),
    opt("Resurrect", "Bring it back after a reboot, if it was on (always with remote control)",
      sw(e.resurrect, "Resurrect", () => act({ action: "resurrect", on: !e.resurrect, ...ref }), wait), pulseIcon())));  // a setting: off too

  out.push(el("span", "SESSION", "lab"), kv([
    ["Status", (MARK[e.mark] ? l.label : on ? statusText(e) : l.label.replace(/^off since.*/, "Off")) + (e.gone ? " · conversation deleted" : "")], ["Memory", on ? size(e.mem_kb) : ""], ["Permissions", perm], ["Launcher", e.launcher ? tilde(e.launcher) : ""], ["Claude's name", on && e.claude_name !== e.tmux ? e.claude_name + (e.claude_name_kept ? " (from an old job record of its own)" : "") : ""], ["tmux", e.tmux], ["Session id", e.session_id],
    ["Length", typeof e.conv_lines === "number" ? e.conv_lines.toLocaleString("en") + " lines · " + bytes(e.conv_bytes) : ""],
    ["Can be deleted", !e.gone && typeof e.delete_at === "number" ? "from " + dayMonth(e.delete_at) + " (at the earliest)" : ""],
    ["Claudes", e.claudes > 1 ? e.claudes : ""],
    ["Last on", full(e.last_on)], ["Last off", full(e.last_off)]]));
  out.push(...historyBlock(e));
  out.push(kids(el("div", null, "acts"),
    btn("Rename", "", async () => {
      // claude may go by another name (favorited while it ran, renamed while busy): the same name
      // then still sends it to claude
      const drift = on && e.claude_name && e.claude_name !== e.tmux;
      const name = await ask({ title: `Rename ${e.tmux}`, ok: "Rename",
        text: drift ? `Claude goes by ${e.claude_name}. Rename sends it NAME-${e.id4}, also to claude.ai (when idle).`
                    : `It becomes NAME-${e.id4}.` + (on ? " If idle, claude takes it too, also in claude.ai." : ""),
        input: { value: e.name, check: (v) => /^[a-z0-9][a-z0-9-]{0,30}$/.test(v) ? "" : "a-z, 0-9 and -, starting with a letter or digit, up to 31" } });
      if (name === null || (name === e.name && !drift)) return;
      await act({ action: "rename", name, ...ref });
    }, wait),
    ...renewAct(e, ref, on && rs === "live", wait),
    btn("Forget", "danger", async () => {
      if (!await ask({ title: `Forget ${e.tmux}?`, text: "A running session is left alone; only the favorite goes.", ok: "Forget", danger: true })) return;
      const j = await act({ action: "forget", ...ref });
      if (j.ok) closeSheet();
    }, wait)));
  return out;
}

// New claude.ai session (asctl rc ID renew), while its remote control is live: the claude.ai
// session a conversation keeps across restarts and moves keeps its old title (a rename sent to
// one another machine made did not stick); a new one starts with its title.
function renewAct(e, ref, live, wait) {
  if (!live) return [];
  return [btn("New claude.ai session", "", async () => {
    if (!await ask({ title: `New claude.ai session for ${e.tmux}?`, ok: "New session",
      text: `Remote control goes off and on again: claude.ai gets a new session named ${e.claude_name || e.tmux}. `
            + "The old claude.ai link stops working; the conversation goes on. Done only while claude is idle." })) return;
    await act({ action: "rc_renew", ...ref });
  }, wait)];
}

// Restart in tmux for a Duplicate (each copy ends, one starts in its tmux session) and for a
// claude that ended with its tmux session up (claude again in its pane): only when asctl can,
// else why not; the page names the state it saw (expect), so a state changed meanwhile is refused.
function restartActs(e, ref, ended, dup, wait) {
  const out = [];
  if (dup && e.copies) {
    const busy = e.copies.filter((c) => c.busy);
    if (busy.length) {
      out.push(el("div", "Restart in tmux once every copy is idle: "
        + busy.map((c) => `claude ${c.pid} in ${c.where}: ${c.busy}`).join("; ") + ".", "warn"));
    } else {
      out.push(kids(el("div", null, "acts"), btn("Restart in tmux", "p", async () => {
        if (!await ask({ title: `Restart ${e.tmux} in tmux?`, ok: "Restart in tmux", danger: true,
          text: "These claudes end:\n" + e.copies.map((c) => `• claude ${c.pid} in ${c.where}`).join("\n")
            + `\n\nThen one starts in tmux session ${e.tmux}, on the same conversation as the copy that wrote last left it.`
            + " Anything typed and not sent is lost." })) return;
        await act({ action: "restart", expect: "duplicate", ...ref });
      }, wait)));
    }
  }
  if (ended && typeof e.again === "string") {
    if (e.again) {
      out.push(el("div", `Restart in tmux is not possible: ${e.again}. Off closes its tmux session; then turn it on.`, "warn"));
    } else {
      out.push(kids(el("div", null, "acts"), btn("Restart in tmux", "p", async () => {
        if (!await ask({ title: `Restart ${e.tmux} in tmux?`, ok: "Restart in tmux",
          text: `Claude starts again in tmux session ${e.tmux}, in the pane it ended in, on the same conversation.` })) return;
        await act({ action: "restart", expect: "ended", ...ref });
      }, wait)));
    }
  }
  return out;
}

// Trust folder: only on a yes to the page's own warning, which names the folder; asctl answers
// Claude Code's prompt for its own record of it (the page sends only which favorite).
async function trustFolder(e) {
  if (!await ask({ title: "Trust this folder?", ok: "Trust and start", danger: true,
    text: `Claude Code will be able to read, edit, and execute files in ${tilde(e.cwd)}, and use the folder's own settings.\n\n` +
          "Only trust a folder whose contents you know: a project you made, or code from someone you trust." })) return null;
  return act({ action: "trust", id: e.id4, tmux: e.tmux });
}

function favoriteButton(sid, off) {
  return btn("☆ Favorite", "p", async () => {
    const j = await act({ action: "fav", ref: sid });
    if (j.ok) { closeSheet(); loadPast(); }
  }, off || pending.has(sid));
}

function activeSheet(x) {
  const [label] = STATUS[x.status] || STATUS.unknown;
  return [el("h2", x.name || "Unnamed claude"), el("div", tilde(x.cwd), "s2 mono"),
    x.duplicate ? el("div", "Another claude holds the same session id.", "warn bad") : null,
    el("span", "SESSION", "lab"),
    kv([["Status", statusText(x) || label], ["Claude's name", x.claude_name !== x.name ? x.claude_name : ""],
        ["tmux", x.tmux || "not in tmux"], ["Pid", x.pid], ["Session id", x.session_id]]),
    el("div", "Not a favorite: a reboot will not bring it back. Favorite it to turn it on and off here.", "res"),
    kids(el("div", null, "acts"), favoriteButton(x.session_id))];
}

// A past conversation's folder: the one it was started in (asc/past.py). Not known, or gone: the
// page cannot favorite it, asctl fav --cwd can, with the folder to use.
function pastSheet(c) {
  const why = !c.cwd ? "The folder it was started in is not known."
    : c.gone ? "Its folder no longer exists." : "";
  return [el("h2", c.title || "Untitled"), el("div", c.cwd ? tilde(c.cwd) : "Folder not known", "s2 mono"),
    why ? el("div", `${why} Favorite it from a terminal with the folder to use: asctl fav ${c.session_id} --cwd FOLDER`, "warn bad") : null,
    el("span", "CONVERSATION", "lab"), kv([["Last active", full(c.mtime)], ["Session id", c.session_id]]),
    el("div", "Favorite it to resume it in its own tmux session.", "res"),
    kids(el("div", null, "acts"), favoriteButton(c.session_id, !!why))];
}

// --- a new session: a favorite in a folder pasted by path, started at once (asctl new) -------
const newForm = { name: "", path: "", rc: true };  // Remote control on unless turned off
function newSheet() {
  const f = newForm, err = el("div", "", "res err");
  const field = (label, key, hint) => {
    const i = el("input");
    Object.assign(i, { type: "text", name: key, value: f[key], placeholder: hint, autocomplete: "off", autocapitalize: "none", spellcheck: false });
    i.setAttribute("aria-label", label);
    i.addEventListener("input", () => { f[key] = i.value.trim(); err.textContent = ""; });
    return kids(el("label", null, "fl"), el("span", label.toUpperCase(), "lab"), i);
  };
  const toggle = (label, on, flip) => {
    const b = sw(on(), label, () => { flip(); b.setAttribute("aria-checked", String(on())); });
    return b;
  };
  return [el("h2", "New session"),
    el("div", "A new favorite in auto mode. Paste the folder's path (pwd); an untrusted folder waits for Trust folder on its card.", "s2"),
    field("Session name", "name", "my-app"),
    field("Folder", "path", "~/projects/app"),
    el("span", "SETTINGS", "lab"),
    kids(el("div", null, "opts"),
      opt("Remote control", "Reach it from claude.ai and the app",
        toggle("Remote control", () => f.rc, () => { f.rc = !f.rc; }))),
    err,
    kids(el("div", null, "acts"), btn("Create and start", "p", async () => {
      if (pending.has(f.path)) return;  // one already on its way (the sheet closed and opened again)
      if (!f.name) { err.textContent = "Give the session a name first."; return; }
      if (!/^[a-z0-9][a-z0-9-]{0,30}$/.test(f.name)) {
        err.textContent = "Name: a-z, 0-9 and -, starting with a letter or digit, up to 31"; return;
      }
      if (!f.path) { err.textContent = "Paste the folder's path first."; return; }
      const j = await act({ action: "new", name: f.name, path: f.path, rc: f.rc });
      if (j.ok) {
        Object.assign(newForm, { name: "", path: "", rc: true });
        if (sheetOf && sheetOf.kind === "new") closeSheet();  // not another sheet opened meanwhile
      }
    }))];
}

function renderSheet() {
  const sheet = $("sheet");
  if (sheetOf.kind === "settings") {
    if (sheetSig !== "settings") {  // drawn once, like New session
      sheetSig = "settings";
      const x = el("button", "\u2715", "x");
      x.type = "button";
      x.setAttribute("aria-label", "Close");
      x.addEventListener("click", () => closeSheet());
      sheet.replaceChildren(x, ...settingsSheet());
    }
    syncSettings();
    return;
  }
  if (sheetOf.kind === "new") {
    if (sheetSig === "new") return;  // drawn once: a refresh never redraws it under the typing
    sheetSig = "new";
    const x = el("button", "✕", "x");
    x.type = "button";
    x.setAttribute("aria-label", "Close");
    x.addEventListener("click", () => closeSheet());
    sheet.replaceChildren(x, ...newSheet());
    return;
  }
  // never redraw under the user's typing
  if (sheet.contains(document.activeElement) && document.activeElement.tagName === "TEXTAREA") return;
  let item = null, body = null;
  if (sheetOf.kind === "fav") item = S && S.favorites.find((e) => e.id4 === sheetOf.key);
  else if (sheetOf.kind === "active") item = S && S.active.find((x) => x.pid === sheetOf.key);
  else item = past.find((c) => c.session_id === sheetOf.key);
  if (!item) { closeSheet(); return; }
  // A redraw replaces every button: only when the data changed, or a tap lands on a removed one.
  // The memory figure changes on every refresh: it alone is updated in place.
  const id = sheetOf.kind === "fav" ? item.id4 : item.session_id;
  const h = sheetOf.kind === "fav" && hist.get(id);  // its history too: new events, or more of it open
  const sig = sheetOf.kind + ":" + pending.has(id) + ":" + (h ? h.length + ":" + (h[0] ? h[0].t + h[0].kind : "") : "-") +
              ":" + (histOpen.get(id) || 0) + ":" + JSON.stringify({ ...item, mem_kb: 0 });
  if (sig === sheetSig) {
    const mem = sheet.querySelector('dd[data-k="Memory"]');  // the one figure that moves on its own
    if (mem && item.mem_kb) mem.textContent = size(item.mem_kb);
    return;
  }
  sheetSig = sig;
  body = sheetOf.kind === "fav" ? favSheet(item) : sheetOf.kind === "active" ? activeSheet(item) : pastSheet(item);
  const x = el("button", "✕", "x");
  x.type = "button";
  x.setAttribute("aria-label", "Close");
  x.addEventListener("click", () => closeSheet());
  const scroll = sheet.scrollTop, controls = () => [...sheet.querySelectorAll("button, textarea")];
  const focused = controls().indexOf(document.activeElement);
  sheet.replaceChildren(x, ...body.filter(Boolean));
  sheet.scrollTop = scroll;
  const t = controls()[focused];
  if (focused >= 0) (t && !t.disabled ? t : x).focus();  // the keyboard stays where it was
}

// Closing from the page goes Back one entry (the one openSheet pushed). That Back lands later; a
// sheet opened before it lands waits for it, or the Back would close the new sheet.
let backPending = null;  // {timer, then: [kind, key] | null} while our own Back is on its way
let opener = null;       // what had the focus before the sheet opened: it gets it back
function backDone() {
  const then = backPending.then;
  clearTimeout(backPending.timer);
  backPending = null;
  if (then) openSheet(...then);
}

function openSheet(kind, key) {
  if (backPending) { backPending.then = [kind, key]; return; }
  const first = !sheetOf;
  sheetOf = { kind, key };
  sheetSig = "";
  renderSheet();
  if (!sheetOf) return;
  if (kind === "fav") loadHist(key);
  if (first) opener = document.activeElement;
  // the page behind is out of reach (Tab, screen readers) while the sheet is open
  for (const c of document.body.children) if (c.id !== "scrim" && c.id !== "toast" && c.id !== "dscrim") c.inert = true;
  $("scrim").classList.add("on");
  document.documentElement.classList.add("locked");  // the page under the sheet does not scroll
  $("sheet").scrollTop = 0;
  $("sheet").querySelector(".x").focus();
  if (first) history.pushState({ sheet: true }, "");  // the phone's Back closes the sheet
}
function closeSheet(fromBack) {
  if (!sheetOf) return;
  if (ask.cancel) ask.cancel();
  sheetOf = null;
  hist.clear();
  histOpen.clear();
  histV = null;
  $("scrim").classList.remove("on");
  document.documentElement.classList.remove("locked");
  for (const c of document.body.children) c.inert = false;
  if (opener && opener.isConnected) opener.focus({ preventScroll: true });
  opener = null;
  if (!fromBack && history.state && history.state.sheet) {
    backPending = { timer: setTimeout(backDone, 3000), then: null };  // in case no popstate comes
    history.back();
  }
}
window.addEventListener("popstate", () => {
  if (backPending) backDone();
  else if (!(history.state && history.state.sheet)) closeSheet(true);  // Forward onto a sheet entry: nothing
});
// a reload on the sheet's entry: no sheet is open, so the entry must not cost an extra Back
if (history.state && history.state.sheet) history.replaceState(null, "");
$("scrim").addEventListener("click", (ev) => { if (ev.target === $("scrim")) closeSheet(); });
document.addEventListener("keydown", (ev) => { if (ev.key === "Escape" && sheetOf) closeSheet(); });

// --- Back ------------------------------------------------------------------------------------
// Back: this page opened in the same window by another app on this machine (the serve dashboard's
// installed app, with this serve set to open in "This app"), where no browser back button shows.
// backFrom gives that app's URL, or null: no referrer or not a URL, another scheme or host, this
// page's own origin (a reload), not an installed app's window (a browser tab has its own back), or
// nothing to go back to. As the approve page's Back. app() is asked only once the referrer passes.
function backFrom(ref, here, app, depth) {
  let from = null;
  try { from = new URL(ref); } catch (e) { return null; }
  if (from.protocol !== here.protocol || from.hostname !== here.hostname || from.origin === here.origin) return null;
  return app() && depth >= 2 ? from : null;
}
// The link shows only then; a tap goes back in history (that app as it was left), its href only
// in case the tap does not run this.
function backLink() {
  const from = backFrom(document.referrer, location,
    () => window.matchMedia("(display-mode: standalone)").matches === true || navigator.standalone === true, history.length);
  if (!from) return;
  const b = $("back");
  b.href = from.origin + "/"; b.title = `Back to ${from.host}`; b.hidden = false;
  b.addEventListener("click", (ev) => { ev.preventDefault(); history.back(); });
}

// --- start -----------------------------------------------------------------------------------
backLink();
let pastTimer;
$("q").addEventListener("input", () => { clearTimeout(pastTimer); pastTimer = setTimeout(loadPast, 300); });
$("rf").addEventListener("click", () => { refresh(); loadPast(); });
$("gear").addEventListener("click", () => openSheet("settings", "settings"));
setInterval(() => { if (document.visibilityState === "visible") refresh(); }, 5000);
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") { lastOk = Math.max(lastOk, Date.now() - 5000); refresh(); }
});
refresh();
loadPast();

// The installed app: a worker makes it installable (sw.js passes everything to the network).
if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw.js").catch(() => {});
// iPhone: without a startup image of the exact screen size, iOS shows black before the first
// paint, and Safari ignores the manifest for it. Draw plain white ones for this screen and common
// neighbours (iOS wants an exact match; some models report the height off by the notch). Safari
// takes them when the user taps "Add to Home Screen".
(function iosStartupImages() {
  if (!/iP(hone|ad|od)/.test(navigator.userAgent) || window.navigator.standalone) return;
  const dpr = window.devicePixelRatio || 1;
  const sizes = new Set([`${screen.width}x${screen.height}`]);
  for (const [a, b] of [[390, 844], [393, 852], [402, 874], [430, 932], [440, 956], [375, 812], [414, 896],
                        [428, 926], [375, 667], [414, 736]]) sizes.add(`${a}x${b}`);
  for (const sz of sizes) {
    const [w, h] = sz.split("x").map(Number);
    for (const [cw, ch, orient] of [[w, h, "portrait"], [h, w, "landscape"]]) {
      const c = document.createElement("canvas");
      c.width = cw * dpr; c.height = ch * dpr;
      const g = c.getContext("2d");
      g.fillStyle = "#ffffff"; g.fillRect(0, 0, c.width, c.height);
      const l = document.createElement("link");
      l.rel = "apple-touch-startup-image"; l.href = c.toDataURL("image/png");
      l.media = `screen and (device-width: ${w}px) and (device-height: ${h}px) and ` +
                `(-webkit-device-pixel-ratio: ${dpr}) and (orientation: ${orient})`;
      document.head.appendChild(l);
    }
  }
})();
