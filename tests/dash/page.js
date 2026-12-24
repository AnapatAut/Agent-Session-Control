// The page's own logic (asc/web/app.js) without a browser: what a favorite's row says, and how
// its history reads (labels, the text cleaned of pids, session ids and the home folder, repeats
// folded). The browser objects are stubs that answer everything; nothing is drawn.
//   node tests/dash/page.js <repo>     prints ok/FAIL lines; exit 0 = all passed
"use strict";
const vm = require("vm"), fs = require("fs"), path = require("path");
const stub = new Proxy(function () {}, {
  get: (t, k) => (k === Symbol.toPrimitive ? () => "" : k === "then" ? undefined : stub),
  apply: () => stub, construct: () => stub, has: () => false,
});
const ctx = vm.createContext({ document: stub, window: stub, navigator: {}, location: stub, history: stub, URL,
  setInterval() {}, setTimeout() {}, clearTimeout() {}, fetch: () => new Promise(() => {}), console });
// Loaded as a page opened directly (the stubs: no referrer, no history); an error is kept for the
// first check below, so the checks after it still run.
let loadErr = null;
try { vm.runInContext(fs.readFileSync(path.join(process.argv[2], "asc/web/app.js"), "utf8"), ctx); } catch (e) { loadErr = e; }
const run = (code) => vm.runInContext(code, ctx);
let fail = 0;
const later = [];  // checks whose code gives a promise (act): judged once it settles, at the end
ctx.LATER = later;  // for a check that stubs ask and act: it waits for the others first
const check = (name, code) => {
  let got;
  try { got = run(code); } catch (e) { got = e; }
  const judge = (got) => {
    if (got === true) console.log("  ok    page: " + name);
    else { console.log("  FAIL  page: " + name + "\n" + String(got).replace(/^/gm, "        got: ")); fail++; }
  };
  if (got && typeof got.then === "function") later.push(got.then(judge, judge)); else judge(got);
};

// A home folder put together at run time, so the privacy check does not read it as a real one.
const HOME = ["", "home", "demo"].join("/");
run(`var T = Math.floor(Date.now() / 1000);
S = { home: "${HOME}", boot: { todo: ["0003", "0004", "0005"], why: "memory: watched for under 30 s" }, favorites: [
  { id4: "0001", state: "on", status: "waiting", waiting_for: "", status_at: T - 60, claudes: 1 },
  { id4: "0002", state: "off", resurrect: true, last_off: T - 60 },
  { id4: "0003", state: "on", status: "idle", claudes: 1 },
  { id4: "0004", state: "off (wanted on)", resurrect: true },
  { id4: "0005", state: "off (wanted on)", resurrect: true },
  { id4: "0006", state: "off", resurrect: false } ] };
var F = (id) => S.favorites.find((e) => e.id4 === id);`);

check("the page's script runs to its end, opened directly (no referrer)", loadErr === null ? "true" : `${JSON.stringify(String(loadErr))}`);
check("Settings: the version line, asctl and what the server runs; none without one", `(() => {
  const plain = el; let seen = null;
  el = (t, x, c) => { if (c === "ver") seen = x; return plain(t, x, c); };
  try {
    S.version = "1.2.3 (release 0123456789ab)";
    const withIt = settingsSheet().length === 3 && seen === "asctl 1.2.3 (release 0123456789ab)";
    delete S.version; seen = null;
    return withIt && settingsSheet().length === 2 && seen === null;
  } finally { el = plain; delete S.version; }
})()`);
check("linger off, set up: a note to run asctl setup again, beside a watcher's; linger on or not known, or not set up: none of it", `(() => {
  const t = (o) => setupNotes(Object.assign({ setup: true, watch_at: T, time: T }, o)).map((x) => x[0] + " / " + x[1]);
  const lg = "Linger is off: after a reboot, favorites come back only once you log in. Run asctl setup again to turn it on. / notice";
  return JSON.stringify(t({ linger: false })) === JSON.stringify([lg]) && t({ linger: true }).length === 0 && t({ linger: null }).length === 0
    && t({ linger: false, watch_at: null }).length === 2 && t({ linger: false, watch_at: null })[1] === lg
    && JSON.stringify(t({ setup: false, linger: false })) === JSON.stringify(["Not set up: favorites won't come back after a reboot. Run asctl setup. / notice"]);
})()`);
check("dash.json's old name: a note to remove it, first among the notes; none without one, or for anything but true", `(() => {
  const t = (o) => setupNotes(Object.assign({ setup: true, watch_at: T, time: T }, o)).map((x) => x[0] + " / " + x[1]);
  const nm = "dash.json's \\"name\\" is no longer used: the app is named after the machine (\\"show_user\\": true adds your account). Remove it. / notice";
  return JSON.stringify(t({ old_name: true })) === JSON.stringify([nm]) && t({ old_name: true, linger: false })[0] === nm
    && t({ old_name: true, linger: false }).length === 2
    && [false, undefined, null, "true", 1].every((v) => t({ old_name: v }).length === 0);
})()`);
check("Claude Code's login gone: one note, first, with when it expired (that day: the time; another day: day, month and time) and the claudes by name (up to three; more: two and how many more); none without, or with no number or no claude", `(() => {
  const t = (o) => setupNotes(Object.assign({ setup: true, watch_at: T, time: T }, o)).map((x) => x[0] + " / " + x[1]);
  const n = new Date(T * 1000), day = new Date(n.getFullYear(), n.getMonth(), n.getDate(), 0, 5).getTime() / 1000;
  const before = new Date(n.getFullYear(), n.getMonth(), n.getDate() - 2, 13, 9).getTime() / 1000;
  const cs = (...names) => names.map((name) => ({ sid: "s-" + name, name, since: day }));
  const lo = (since, ...names) => ({ logout: { since, why: "OAuth token unavailable", claudes: cs(...names) } });
  const note = (w, who) => "Claude Code's login expired " + w + ": Remote Control dropped in " + who + ". Run /login in any one; they all reconnect. / notice";
  return JSON.stringify(t(lo(day, "a-1"))) === JSON.stringify([note("at 00:05", "a-1")])
    && t(lo(day, "a-1", "b-2"))[0] === note("at 00:05", "a-1 and b-2")
    && t(lo(day, "a-1", "b-2", "c-3"))[0] === note("at 00:05", "a-1, b-2 and c-3")
    && t(lo(day, "a-1", "b-2", "c-3", "d-4", "e-5", "f-6"))[0] === note("at 00:05", "a-1, b-2 and 4 more")
    && t(lo(day, ""))[0] === note("at 00:05", "a claude")
    && t(lo(before, "a-1"))[0] === note("on " + new Date(before * 1000).toLocaleDateString([], { day: "numeric", month: "short" }) + ", 13:09", "a-1")
    && t(Object.assign(lo(day, "a-1"), { linger: false })).length === 2 && t(Object.assign(lo(day, "a-1"), { old_name: true }))[0] === note("at 00:05", "a-1")
    && [null, undefined, {}, { since: "1", claudes: cs("a") }, { since: day }, { since: day, claudes: [] }].every((v) => t({ logout: v }).length === 0);
})()`);
check("under the heading: the account @ the host; the host alone from an older server (no account), a blank one or one not text", `(() => {
  const h = "box.example.net";
  return hostLine({ account: "demo" }, h) === ["demo", h].join("@") && hostLine({}, h) === h
    && hostLine({ account: "" }, h) === h && hostLine({ account: ["x"] }, h) === h && hostLine({ account: null }, h) === h;
})()`);
check("1 day ago, 3 days ago", `ago(Date.now() / 1000 - 86400) === "1 day ago" && ago(Date.now() / 1000 - 3 * 86400) === "3 days ago"`);
check("the time it was updated: day, month, year and seconds", `stamp(new Date(2026, 10, 4, 11, 27, 42)) === "4 Nov 2026, 11:27:42"`);
check("outside its tmux session: where it runs", `look({ state: "on (outside its tmux session)", tmux: "x-0001",
  outside: { how: "terminal", text: "a terminal outside tmux (orca-ide, pts/27)", busy: "" } }).why
  === "Its claude runs in a terminal outside tmux (orca-ide, pts/27), not in tmux session x-0001."`);
check("waiting with no reason: a prompt in its pane", `statusText(F("0001")).startsWith("Waiting for you (a prompt in its pane) since ")`);
check("waiting: the row's hint, not a why (the sheet says it in Status)",
  `look(F("0001")).hint === "A prompt in its pane, since " + hm(new Date((T - 60) * 1000)) && !look(F("0001")).why`);
check("waiting for something named: that", `look(Object.assign({}, F("0001"), { waiting_for: "approve Bash" })).hint.startsWith("approve Bash, since ")`);
check("resurrect on but off: no line on its row (it keeps its height); its sheet says a reboot brings back only favorites that were on", `(() => { const l = look(F("0002"));
  return l.group === "off" && l.why === "" && l.resOff === true
    && l.sheetWhy === "Off now: a reboot brings back only favorites that were on, so not this one until it is turned on." || JSON.stringify(l); })()`);
check("resurrect on: its row's tag only a heartbeat (no text), its title and label say it; off: amber, why in both; resurrect off: no tag", `(() => {
  const d = document, mk = (tag) => ({ tag, textContent: "", className: "", title: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, getAttribute(k) { return this.attrs[k]; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  const ids = ["0002", "0003r", "0006"];
  try {
    const all = (x) => [x, ...(x.kids || []).flatMap(all)];
    const tagOf = (e) => all(favRow(e)).filter((x) => String(x.className || "").split(" ").includes("beat"))
      .map((x) => [x.className, x.textContent, x.title, x.attrs.role, x.attrs["aria-label"],
                   x.kids.map((k) => [k.tag, k.attrs.viewBox, k.attrs["aria-hidden"], k.kids.map((q) => q.tag + " " + q.attrs.d)])]);
    const off = tagOf(F("0002")), on = tagOf(Object.assign({}, F("0003"), { id4: "0003r", resurrect: true })), none = tagOf(F("0006"));
    const why = all(favRow(F("0002"))).filter((x) => String(x.className || "").split(" ").includes("why"));
    const icon = [["svg", "0 0 24 24", "true", ["path M1 12h5l3-9 6 18 3-9h5"]]], OFF = "Resurrect on. Off now: a reboot brings back only favorites that were on";
    return JSON.stringify([off, on, none, why.length]) === JSON.stringify([[["tag beat wait", "", OFF, "img", OFF, icon]],
        [["tag beat ", "", "Resurrect on: a reboot brings it back", "img", "Resurrect on: a reboot brings it back", icon]], [], 0])
      || JSON.stringify([off, on, none, why.map((x) => x.textContent)]);
  } finally { document = d; for (const i of ids) { rows.delete("fav:" + i); used.delete("fav:" + i); } }
})()`);
check("a row: its name and folder, its tags, its arrow, and a reason under them when it has one; no note column (nothing filled it)", `(() => {
  const d = document, mk = (tag) => ({ tag, textContent: "", className: "", title: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, getAttribute(k) { return this.attrs[k]; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  const keys = ["fav:0006", "fav:0004", "active:4242", "past:s-1"];
  try {
    const parts = (r) => r.kids.map((k) => String(k.className || "").split(" ")[0]);
    const fav = parts(favRow(F("0006"))), why = parts(favRow(F("0004")));
    const act = parts(rowEl("active:4242", () => {}, "idle", "x", "", "~/x", [], "", "")), past = parts(rowEl("past:s-1", () => {}, "blank", "t", "", "~/t", [], "", ""));
    return JSON.stringify([fav, why, act, past]) === JSON.stringify([["head", "meta", "sw"], ["head", "meta", "sw", "why"], ["head", "meta", "sw"], ["head", "meta", "sw"]])
      || JSON.stringify([fav, why, act, past]);
  } finally { document = d; for (const k of keys) { rows.delete(k); used.delete(k); } }
})()`);
check("a favorite's sheet: the same heartbeat before Resurrect's title (where the row's tag is explained); no other title has an icon", `(() => {
  const d = document, all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  try {
    const e = { id4: "0013", name: "h", tmux: "h-0013", cwd: "${HOME}/h", state: "on", resurrect: false, rc: false };
    const xs = favSheet(e).flatMap(all), cls = (y) => String(y.className || "").split(" ");
    const titles = xs.filter((y) => cls(y).includes("t")).map((y) => [y.className, y.textContent,
      (y.kids || []).map((k) => [k.tag, k.textContent || "", k.attrs.viewBox || "", k.attrs["aria-hidden"] || "", (k.kids || []).map((q) => q.attrs.d)])]);
    const want = [["t ico", "", [["svg", "", "0 0 24 24", "true", ["M1 12h5l3-9 6 18 3-9h5"]], ["span", "Resurrect", "", "", []]]]];
    return JSON.stringify(titles) === JSON.stringify(want) || JSON.stringify(titles);
  } finally { document = d; }
})()`);
check("resurrect on but off: its sheet shows why, as a warning under its buttons", `(() => {
  const d = document, all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  try {
    const e = { id4: "0012", name: "r", tmux: "r-0012", cwd: "${HOME}/r", state: "off", resurrect: true, rc: true };
    const warn = (xs) => xs.flatMap(all).filter((y) => String(y.className || "").split(" ").includes("warn")).map((y) => y.textContent);
    const off = warn(favSheet(e)), plain = warn(favSheet(Object.assign({}, e, { resurrect: false })));
    return JSON.stringify([off, plain]) === JSON.stringify([["Off now: a reboot brings back only favorites that were on, so not this one until it is turned on."], []])
      || JSON.stringify([off, plain]);
  } finally { document = d; }
})()`);
check("off, resurrect off: no why", `look(F("0006")).why === ""`);
check("boot: the first still off says what it waits for (one on by hand is passed over)",
  `look(F("0004")).label === "Coming back" && look(F("0004")).why === "Starts once memory has stayed under 80% used for 30 s."`);
check("boot: the next waits its turn", `look(F("0005")).why === "Waits its turn: one start at a time." && look(F("0003")).group === "on"`);
check("boot reasons in words; an odd one passed on", `bootWhy("network: waiting for claude.ai to answer").startsWith("Starts once claude.ai answers")
  && bootWhy("pause: x") === "Starts in a moment." && bootWhy("memory: no recent sample (is the watcher running?)") === "No recent sample (is the watcher running?)."
  && bootWhy("memory: down to 12% available in the last 30 s (a start needs 20% steady)").startsWith("Starts once memory")`);

check("a launcher: its file name as a tag on its row (its path the title); one that can't be used: red, and its row says it won't start unless it has another reason; none: no tag", `(() => {
  const d = document, mk = (tag) => ({ tag, textContent: "", className: "", title: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, getAttribute(k) { return this.attrs[k]; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  const ids = ["0016", "0017", "0018", "0006"];
  try {
    const all = (x) => [x, ...(x.kids || []).flatMap(all)], cls = (x) => String(x.className || "").split(" ");
    const run = (e) => all(favRow(e)).filter((x) => cls(x).includes("run")).map((x) => [x.className, x.textContent, x.title]);
    const why = (e) => all(favRow(e)).filter((x) => cls(x).includes("why")).map((x) => [x.className, x.textContent]);
    const good = Object.assign({}, F("0006"), { id4: "0016", launcher: "${HOME}/.local/bin/claude-work", launcher_why: "" });
    const bad = Object.assign({}, good, { id4: "0017", launcher_why: "others can write to it" });
    const wanted = Object.assign({}, F("0004"), { id4: "0018", resurrect: false, launcher: good.launcher, launcher_why: "it does not exist" });
    const got = [run(good), why(good), run(bad), why(bad), why(wanted), run(F("0006"))];
    const want = [[["tag run mono", "claude-work", "Launcher: ~/.local/bin/claude-work"]], [],
      [["tag run mono bad", "claude-work", "Its launcher ~/.local/bin/claude-work can't be used: others can write to it. It won't start (no plain claude instead) until it is fixed, or cleared: asctl launcher 0017 -"]],
      [["why bad", "Its launcher can't be used: it won't start"]],
      [["why wait", "It should be on but is not: a reboot without resurrect, or a start that failed."]], []];
    return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got);
  } finally { document = d; for (const i of ids) { rows.delete("fav:" + i); used.delete("fav:" + i); } }
})()`);
check("a launcher in its sheet: Launcher under SESSION (its path, mono); one that can't be used: a red line saying why and how to clear it; none: neither", `(() => {
  const d = document, all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  try {
    const e = { id4: "0019", name: "l", tmux: "l-0019", cwd: "${HOME}/l", state: "off", resurrect: false, rc: false, launcher: "${HOME}/lbin/run", launcher_why: "" };
    const look = (x) => { const xs = favSheet(x).flatMap(all), cls = (y) => String(y.className || "").split(" ");
      return [xs.filter((y) => y.dataset && y.dataset.k === "Launcher").map((y) => [y.className, y.textContent]),
              xs.filter((y) => cls(y).includes("warn")).map((y) => [y.className, y.textContent])]; };
    const got = [look(e), look(Object.assign({}, e, { launcher_why: "${HOME}/lbin is not yours, or others can write to it" })),
                 look(Object.assign({}, e, { launcher: null }))];
    const want = [[[["mono", "~/lbin/run"]], []],
      [[["mono", "~/lbin/run"]], [["warn bad", "Its launcher ~/lbin/run can't be used: ~/lbin is not yours, or others can write to it. It won't start (no plain claude instead) until it is fixed, or cleared: asctl launcher 0019 -"]]],
      [[], []]];
    return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got);
  } finally { document = d; }
})()`);
const ev = (kind, text, extra) => JSON.stringify(Object.assign({ t: 1000, kind, by: "page", text }, extra || {}));
const label = (kind, text) => `evLabel(${ev(kind, text)})`, detail = (kind, text) => `evDetail(${ev(kind, text)})`;
check("an end in its pane taken for an Off, and a tmux session closed not by asctl: in words",
  `${label("off", "its claude was ended in its pane (exit 0: /exit or Ctrl-C), not by asctl: no longer wanted on")} === "Ended by you"
    && ${label("off", "claude 4242 ended")} === "Turned off" && ${label("off", "x-0001: its claude was ended in its pane")} === "Turned off"
    && ${label("closed", "its tmux session x-0001 closed, not by asctl (its shell ended, someone closed it, or the tmux server ended)")} === "Tmux session closed (not by asctl)"
    && ${detail("closed", "its tmux session x-0001 closed, not by asctl")} === "" && ${detail("off", "its claude was ended in its pane (exit 0)")} === ""`);
check("rc on/off read from its own words, not from a name with off in it",
  `${label("rc", "back-off-0421: rc on, title 'x' from its next start")} === "Remote control on" && ${label("rc", "a-0421: rc off, off now")} === "Remote control off"`);
check("rc: its name not sent is no switch, and says why",
  `${label("rc", "a-0421: its name not sent to claude.ai: busy")} === "Remote control" && ${detail("rc", "a-0421: its name not sent to claude.ai: busy")} === "Its name not sent to claude.ai: busy"`);
check("resurrect off", `${label("resurrect", "a-0421: resurrect off")} === "Resurrect off"`);
check("launcher changed: in words (its path, or claude itself); a refusal for it: its path without the home",
  `${label("launcher", "l-0019: launcher " + HOME + "/lbin/run (was none)")} === "Launcher changed" && ${detail("launcher", "l-0019: launcher ~/lbin/run (was none)")} === "Now ~/lbin/run"
    && ${detail("launcher", "l-0019: launcher none (was ~/lbin/run)")} === "Now claude itself"
    && ${detail("refused", "launcher: launcher " + HOME + "/lbin/gw: others can write to it")} === "Launcher ~/lbin/gw: others can write to it"
    && ${detail("refused", "on: launcher ~/lbin/run: it does not exist; nothing was started (asctl launcher 0019 - clears it)")} === "Launcher ~/lbin/run: it does not exist; nothing was started (asctl launcher 0019 - clears it)"`);
check("renamed: both forms name the new name",
  `${label("rename", "renamed to db-0421, claude and its claude.ai title too")} === "Renamed to db" && ${label("rename", "renamed: db-0421")} === "Renamed to db"`);
check("followed: a folder, another conversation, one chosen at start",
  `${label("followed", "its claude moved to " + HOME + "/src/x (was " + HOME + "/x)")} === "Folder moved" && ${detail("followed", "its claude moved to " + HOME + "/src/x (was " + HOME + "/x)")} === "Now ~/src/x"
  && ${label("followed", "its claude now holds session a (was b): a branch")} === "New conversation"
  && ${detail("followed", "session a is now b (claude chose it at start)")} === "Claude started in another conversation"`);
check("a refusal: prefix gone, the lock message in words",
  `${detail("refused", "on: 5105 is being started or stopped by another asctl; try again")} === "Busy with another start or stop"`);
check("no pid, session id, tmux command or home folder in a detail",
  `${detail("failed", "x-0421: tmux session started, but no claude came up (see: tmux attach -t =x-0421)")} === "Tmux session started, but no claude came up"
  && ${detail("refused", "off: its claude (2259699) runs outside its tmux session")} === "Its claude runs outside its tmux session"
  && ${detail("waiting", "boot: not started yet: claude 41234 holds session 11111111-2222-4333-8444-555555555555 in " + HOME + "/w")} === "Not started yet: claude holds session … in ~/w"`);
check("ended: the exit, not the label again", `${detail("ended", "claude ended, exit 143 (a signal), its tmux session up; memory: x")} === "Exit 143 (a signal), its tmux session up"`);
check("on and off carry no detail (their text has pids)", `${detail("on", "claude 41234, session x")} === "" && ${detail("off", "claude 1 ended")} === ""`);
check("a long detail is cut", `${detail("refused", "on: " + "w".repeat(400))}.length === 160`);
check("repeats in a row fold into one line, from the first",
  `(() => { const r = (t) => ({ t, kind: "refused", by: "page", text: "on: 0001 is being started or stopped by another asctl; try again" });
    const g = evFold([r(900), r(800), r(700), { t: 600, kind: "on", by: "page", text: "" }, r(500)]);
    return g.length === 3 && g[0].n === 3 && g[0].first === 700 && g[1].n === 1 && g[2].n === 1; })()`);
// A favorite whose claude waits at Claude Code's trust prompt, and the page's Trust folder.
check("waiting for trust: needs attention, names the folder", `(() => { const l = look({ state: "waiting for trust", cwd: "${HOME}/fresh" });
  return l.group === "attention" && l.label === "Waiting for trust"
    && l.why === "Claude Code asks whether to trust ~/fresh. Trust folder lets claude start there; Off closes it."; })()`);
check("waiting at a prompt: needs attention, says what Claude Code asks and where to answer", `(() => {
  const l = look({ state: "waiting at a prompt", tmux: "fresh-0007", prompt: "2 new MCP servers found in this project" });
  const n = look({ state: "waiting at a prompt", tmux: "fresh-0007", prompt: "" });
  return l.group === "attention" && l.label === "Waiting at a prompt" && !isOn({ state: "waiting at a prompt" })
    && l.why === "Claude Code asks: “2 new MCP servers found in this project”. Answer it in its pane (tmux attach -t =fresh-0007); Off closes it."
    && n.why === "Its claude has not come up: Claude Code may ask something in its pane (tmux attach -t =fresh-0007); Off closes it."; })()`);
check("ended, its tmux session up: Restart in tmux named, never Turn on", `(() => {
  const a = look({ state: "ended by a signal (137), tmux up" }), b = look({ state: "tmux up, claude ended (1)" }), c = look({ state: "tmux up, claude ended" });
  return a.label === "Ended unexpectedly" && b.label === "Claude ended" && b.why.startsWith("Claude ended (exit 1); its tmux session is still up.")
    && c.why.startsWith("Claude ended; its tmux session")
    && [a, b, c].every((l) => l.group === "attention" && l.why.endsWith("Restart in tmux starts it there again; Off closes it.") && !/Turn it on/.test(l.why));
})()`);
check("ended by you (exit 0), its tmux session up: off, not attention; Restart in tmux and Off named", `(() => {
  const l = look({ state: "tmux up, claude ended (0)", last_off: 1000 }), t = look({ state: "tmux up, claude ended (10)" });
  return l.group === "off" && l.dot === "" && l.label === "Ended by you"
    && l.why === "Ended by you (exit 0); its tmux session is still up. Restart in tmux starts it again; Off closes the session."
    && t.group === "attention" && t.label === "Claude ended";
})()`);
check("an action of asctl's running (its marker): Starting, Stopping or Restarting in place of its state, never attention", `(() => {
  const a = look({ state: "tmux up, claude ended", mark: "starting" }), b = look({ state: "on", status: "idle", mark: "stopping" }),
    c = look({ state: "ended by a signal (143), tmux up", mark: "restarting" }), d = look({ state: "ended by a signal (143), tmux up", mark: "" });
  return a.label === "Starting…" && a.group === "on" && a.dot === "busy" && a.why === "asctl is starting it: its claude is not up yet."
    && b.label === "Stopping…" && b.group === "off" && b.dot === "busy" && b.why === "asctl is turning it off."
    && c.label === "Restarting…" && c.group === "on" && c.why === "asctl is restarting it, on the same conversation: its claude is not up yet."
    && d.label === "Ended unexpectedly" && d.group === "attention" || JSON.stringify([a, b, c, d]);
})()`);
check("while an action of asctl's runs on it: every control of its sheet waits, its Status says what runs", `(() => {
  const d = document, all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { this.on = f; } });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  try {
    const e = { id4: "0010", name: "m", tmux: "m-0010", cwd: "${HOME}/m", state: "on", status: "idle", claudes: 1, rc: true, rc_live: true };
    const marked = favSheet(Object.assign({}, e, { mark: "stopping" })).flatMap(all), free = favSheet(Object.assign({}, e, { mark: "" })).flatMap(all);
    const btns = (xs) => xs.filter((x) => x.tag === "button");
    const status = marked.find((x) => x.dataset.k === "Status");
    return btns(marked).length > 3 && btns(marked).every((b) => b.disabled === true) && btns(free).some((b) => b.disabled === false)
      && status.textContent === "Stopping…" || JSON.stringify(btns(marked).map((b) => [b.textContent, b.disabled]));
  } finally { document = d; }
})()`);
check("not on: rc and Resurrect stay settings (rc a ring when on for its next start, its tap only the setting, never typed into a claude); on: rc's tap as before", `(() => {
  const d = document, a = act, sent = [], all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { this.on = f; } });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) }; act = async (b) => { sent.push(b); };
  try {
    const e = { id4: "0011", name: "o", tmux: "o-0011", cwd: "${HOME}/o", state: "off", rc: true, resurrect: false };
    const sheet = (x) => favSheet(Object.assign({}, e, x)).flatMap(all);
    const rcOf = (xs) => xs.find((x) => x.tag === "button" && x.className.split(" ").includes("rcb"));
    const xs = sheet({}), rc = rcOf(xs), res = xs.find((x) => x.attrs["aria-label"] === "Resurrect");
    const plain = rcOf(sheet({ rc: false })), live = rcOf(sheet({ state: "on", status: "idle", claudes: 1, rc_live: true }));
    const was = [rc.disabled, rc.className, rc.attrs["aria-pressed"], rc.title, res.disabled, plain.disabled, plain.className, plain.attrs["aria-pressed"], live.className];
    // a tap calls act at once (sync up to its first await): no await while act and document are this check's
    rc.on(); res.on(); rcOf(sheet({ state: "waiting for trust", rc: false })).on(); live.on();
    const want = [false, "btn rcb set", "true", "Remote control on from its next start", false, false, "btn rcb ", "false", "btn rcb live"];
    const says = [{ action: "rc", on: false, next_start: true, id: "0011", tmux: "o-0011" }, { action: "resurrect", on: true, id: "0011", tmux: "o-0011" },
      { action: "rc", on: true, next_start: true, id: "0011", tmux: "o-0011" }, { action: "rc", on: false, id: "0011", tmux: "o-0011" }];
    return JSON.stringify(was) === JSON.stringify(want) && JSON.stringify(sent) === JSON.stringify(says) || JSON.stringify([was, sent]);
  } finally { document = d; act = a; }
})()`);
check("a Duplicate: its conversation, not its name; Restart in tmux named", `(() => { const l = look({ state: "duplicate" });
  return l.label === "Duplicate" && l.group === "attention" && !/its name/.test(l.why) && /Restart in tmux ends them all and starts one/.test(l.why); })()`);
// restartActs and pastSheet with a tiny DOM of plain objects (tag, text, class, children, dataset), so
// what they show is seen
run(`var withDom = (f) => { const d = document; document = { createElement: (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {},
  append(c) { this.kids.push(c); }, addEventListener(t, f) { this.on = f; } }) }; try { return f(); } finally { document = d; } };
var domShown = (xs) => xs.map((x) => x.className.trim() + ":" + (x.textContent || x.kids.map((k) => k.textContent).join("|")));`);
check("New claude.ai session: only while its remote control is live; asks first, naming claude's own name (the title claude.ai takes, not a set rc title) and the old link; then rc_renew", `(async () => {
  const ref = { id: "0009", tmux: "d-0009" }, keep = { ask, act }, asked = [], sent = [];
  const none = withDom(() => renewAct({ tmux: "d-0009", rc_title: "" }, ref, false, false)).length === 0;
  const [b] = withDom(() => renewAct({ tmux: "d-0009", rc_title: "" }, ref, true, false));
  const [c] = withDom(() => renewAct({ tmux: "d-0009", rc_title: "My chat", claude_name: "talk-0009" }, ref, true, true));
  const bOn = b.disabled === false, cOff = c.disabled === true;  // read before a click (which enables it again as it ends)
  let yes = false;
  try {
    ask = async (o) => { asked.push(o); return yes; }; act = async (x) => { sent.push(x); return { ok: true }; };
    await b.on(); const refused = sent.length === 0;
    yes = true; await b.on();
    yes = false; await c.on();
    return none && b.textContent === "New claude.ai session" && bOn && cOff && refused
      && asked[0].title === "New claude.ai session for d-0009?" && asked[0].ok === "New session"
      && asked[0].text === "Remote control goes off and on again: claude.ai gets a new session named d-0009. The old claude.ai link stops working; the conversation goes on. Done only while claude is idle."
      && asked[2].text.includes("a new session named talk-0009.")
      && JSON.stringify(sent) === '[{"action":"rc_renew","id":"0009","tmux":"d-0009"}]' || JSON.stringify([asked, sent]);
  } finally { ask = keep.ask; act = keep.act; }
})()`);
check("Claude Code's cleanup on a row: deleted: a red tag; from 7 days before: an amber one with the days left (none left: soon); earlier, or no period known: none", `(() => {
  const d = document, k = S.keep, mk = (tag) => ({ tag, textContent: "", className: "", title: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, getAttribute(k) { return this.attrs[k]; }, addEventListener() {} });
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  const now = Math.floor(Date.now() / 1000), all = (x) => [x, ...(x.kids || []).flatMap(all)];
  try {
    S.keep = { days: 90, where: "your settings" };
    const tags = (x) => { const id = "07" + String(Math.random()).slice(2, 4); const r = all(favRow(Object.assign({ id4: id, state: "off", name: "c", cwd: "${HOME}/c" }, x)));
      rows.delete("fav:" + id); used.delete("fav:" + id);
      return r.filter((y) => /^tag (bad|wait)$/.test(y.className)).map((y) => [y.className, y.textContent, y.title === (y.className === "tag bad" ? GONE : soonText(Object.assign({ gone: false }, x)))]); };
    const got = [tags({ gone: true }), tags({ delete_at: now + 5 * 86400 - 100 }), tags({ delete_at: now + 7 * 86400 + 100 }), tags({ delete_at: now - 100 })];
    S.keep = null; got.push(tags({ delete_at: now + 86400 }));
    const want = [[["tag bad", "conversation deleted", true]], [["tag wait", "deleted in 5 d", true]], [], [["tag wait", "deleted soon", true]], []];
    return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got);
  } finally { document = d; S.keep = k; }
})()`);
check("Restart in tmux of a Duplicate: a copy busy: a warning naming it, no button; all idle: the button", `(() => {
  const ref = { id: "0009", tmux: "d-0009" };
  const busy = withDom(() => domShown(restartActs({ tmux: "d-0009", copies: [{ pid: 1, where: "its tmux session d-0009", busy: "" },
    { pid: 2, where: "tmux session x", busy: "its claude is working" }] }, ref, false, true, false)));
  const idle = withDom(() => domShown(restartActs({ tmux: "d-0009", copies: [{ pid: 1, where: "a", busy: "" }, { pid: 2, where: "b", busy: "" }] }, ref, false, true, false)));
  return JSON.stringify(busy) === JSON.stringify(["warn:Restart in tmux once every copy is idle: claude 2 in tmux session x: its claude is working."])
    && JSON.stringify(idle) === JSON.stringify(["acts:Restart in tmux"])
    && withDom(() => restartActs({ copies: null }, ref, false, true, false)).length === 0 || JSON.stringify([busy, idle]);
})()`);
check("Restart in tmux of one that ended: again empty (it can): the button; a reason: a warning and Off; not known: nothing", `(() => {
  const ref = { id: "0009", tmux: "d-0009" }, at = (again, ended) => withDom(() => domShown(restartActs({ tmux: "d-0009", again }, ref, ended, false, false)));
  const r = [at("", true), at("its tmux session has 2 panes", true), at(null, true), at("", false)];
  return JSON.stringify(r) === JSON.stringify([["acts:Restart in tmux"],
    ["warn:Restart in tmux is not possible: its tmux session has 2 panes. Off closes its tmux session; then turn it on."], [], []]) || JSON.stringify(r);
})()`);
check("a past conversation: its folder; not known, or gone: a warning with the command to use, Favorite off", `(() => {
  const sid = "cccccccc-dddd-4eee-8fff-000000000001";
  const at = (o) => withDom(() => pastSheet(Object.assign({ session_id: sid, title: "t", mtime: T, cwd: "${HOME}/app", gone: false }, o))).filter(Boolean);
  const shown = (o) => domShown(at(o)).filter((x) => /^(s2 mono|warn bad):/.test(x));
  const off = (o) => at(o).find((x) => x.className === "acts").kids[0].disabled;
  const how = "Favorite it from a terminal with the folder to use: asctl fav " + sid + " --cwd FOLDER";
  const r = [shown({}), shown({ cwd: "" }), shown({ gone: true })];
  return JSON.stringify(r) === JSON.stringify([["s2 mono:~/app"], ["s2 mono:Folder not known", "warn bad:The folder it was started in is not known. " + how],
    ["s2 mono:~/app", "warn bad:Its folder no longer exists. " + how]])
    && off({}) === false && off({ cwd: "" }) === true && off({ gone: true }) === true || JSON.stringify([r, off({}), off({ cwd: "" }), off({ gone: true })]);
})()`);
check("folder changed (asctl cwd): its label, the new folder; its refusal without the command's prefix",
  `${label("cwd", "x-0421: folder " + HOME + "/new (was " + HOME + "/old)")} === "Folder changed" && ${detail("cwd", "x-0421: folder " + HOME + "/new (was " + HOME + "/old)")} === "Now ~/new"
  && ${detail("refused", "cwd: x-0421 is on: its folder changes only while it is off")} === "X-0421 is on: its folder changes only while it is off"`);
check("unknown (tmux did not answer): needs attention, says nothing is changed", `(() => { const l = look({ state: "unknown" });
  return l.group === "attention" && l.label === "Unknown" && !isOn({ state: "unknown" })
    && l.why === "tmux did not answer, so whether it runs is not known. Nothing is changed until tmux answers."; })()`);
check("new, trusted, untrusted: in words",
  `evLabel({ kind: "new" }) === "Created" && evLabel({ kind: "trusted" }) === "Folder trusted" && evLabel({ kind: "untrusted" }) === "Waiting for trust"`);
check("MCP server(s) not used, another prompt: in words, the servers named",
  `evLabel({ kind: "mcp", text: "Claude Code asked whether to use MCP server supa of ${HOME}/x/.mcp.json: not used (Esc)" }) === "MCP server supa not used"
    && evLabel({ kind: "mcp", text: "Claude Code asked whether to use MCP servers supa, beta of ${HOME}/x/.mcp.json: none used" }) === "MCP servers supa, beta not used"
    && evLabel({ kind: "mcp", text: "" }) === "MCP server not used" && evLabel({ kind: "prompt" }) === "Waiting at a prompt"`);

// act and Trust folder themselves, with a fetch that records what is sent and the confirm
// answered no, then yes; one after the other (chain): each sets the page's fetch and ask
run("var chain = Promise.resolve();");
// followRelease: a page from release A, the state from B. Each check sets what it needs and puts
// back what it changed; fetch answers the page as given, location.reload counts. One at a time
// (chain).
run(`var relTry = (o) => (chain = chain.then(async () => {
  const keepRender = render;
  render = () => {};  // drawing is not what is tested (the stubs' state is not a whole one)
  const keep = { doc: globalThis.document, pageVer, S, version: S.version, sheetOf, fetch, location: globalThis.location, ss: globalThis.sessionStorage, cancel: ask.cancel };
  let loads = 0, asked = 0;
  pageVer = "1.1.0 (release aaaaaaaaaaaa)"; S.version = "1.2.0 (release bbbbbbbbbbbb)";
  sheetOf = null; ask.cancel = null;
  // the search box as given (empty), every other element the stub
  const docWith = (q) => ({ getElementById: (id) => (id === "q" ? { value: q } : keep.doc.getElementById(id)), querySelector: () => null });
  globalThis.document = docWith("");
  globalThis.location = { href: "https://h/u/", reload() { loads++; } };
  globalThis.fetch = async (u, opt) => {
    if (u === "api/state") return { ok: true, json: async () => Object.assign({}, S, { version: "1.2.0 (release bbbbbbbbbbbb)" }) };
    asked++; if (o.down) throw new TypeError("network"); return { ok: !o.status || o.status === 200 };
  };
  const store = new Map(o.stored ? [["asc-reloaded", o.stored]] : []);
  globalThis.sessionStorage = o.noStorage ? { getItem() { throw new Error("blocked"); }, setItem() { throw new Error("blocked"); } }
    : { getItem: (k) => store.has(k) ? store.get(k) : null, setItem: (k, v) => store.set(k, String(v)) };
  if (o.q) globalThis.document = docWith(o.q);
  if (o.set) o.set();
  try {
    // o.refresh: through an update of the state, as the page gets one every 5 s
    const first = o.refresh ? (async () => { await refresh(); for (let i = 0; i < 50; i++) await null; return loads === 1; })() : followRelease();
    const second = o.twice ? await followRelease() : undefined;
    const r = await first;
    return { r, second, loads, asked, stored: store.get("asc-reloaded") || null };
  } finally {
    pending.clear();
    globalThis.document = keep.doc; render = keepRender; S = keep.S; pageVer = keep.pageVer; S.version = keep.version; sheetOf = keep.sheetOf; ask.cancel = keep.cancel;
    globalThis.fetch = keep.fetch; globalThis.location = keep.location; globalThis.sessionStorage = keep.ss;
  }
}).catch((e) => e));  // a check that throws gives its error (a FAIL), and the chain goes on`);
check("a new release: the page loads again, once it answers", `relTry({}).then((x) => x.r === true && x.loads === 1 && x.asked === 1 && x.stored === "1.2.0 (release bbbbbbbbbbbb)" || JSON.stringify(x))`);
check("an update of the state from a new release: the page loads again", `relTry({ refresh: true }).then((x) => x.r === true && x.loads === 1 || JSON.stringify(x))`);
check("the page's own version: its meta's, none without one", `pageVersion({ querySelector: (q) => q === 'meta[name="asctl-version"]' ? { content: "1.2.0 (release bbbbbbbbbbbb)" } : null })
  === "1.2.0 (release bbbbbbbbbbbb)" && pageVersion({ querySelector: () => null }) === "" && pageVersion({ querySelector: () => ({}) }) === ""`);
check("the same version, none, or a page without one: no load", `(async () => {
  const same = await relTry({ set() { S.version = pageVer; } }), none = await relTry({ set() { delete S.version; } });
  const odd = await relTry({ set() { S.version = 7; } }), empty = await relTry({ set() { S.version = ""; } });
  const noPage = await relTry({ set() { pageVer = ""; } });
  return [same, none, odd, empty, noPage].every((x) => x.r === false && x.loads === 0 && x.asked === 0) || JSON.stringify([same, none, odd, empty, noPage]);
})()`);
check("a sheet open, a question asked, an action running, a search typed: no load (the next update tries again)", `(async () => {
  const sheet = await relTry({ set() { sheetOf = { kind: "new", key: "new" }; } });
  const q = await relTry({ set() { ask.cancel = () => {}; } });
  const act = await relTry({ set() { pending.add("0001"); } });
  const typed = await relTry({ q: "db" });
  return [sheet, q, act, typed].every((x) => x.r === false && x.loads === 0 && x.asked === 0) || JSON.stringify([sheet, q, act, typed]);
})()`);
check("the page not answering (502, the network down): it stays, the next update tries again", `(async () => {
  const bad = await relTry({ status: 502 }), down = await relTry({ down: true });
  return [bad, down].every((x) => x.r === false && x.loads === 0 && x.asked === 1 && x.stored === null) || JSON.stringify([bad, down]);
})()`);
check("loaded again for that version once already: not again", `relTry({ stored: "1.2.0 (release bbbbbbbbbbbb)" }).then((x) => x.r === false && x.loads === 0 && x.asked === 0 || JSON.stringify(x))`);
check("sessionStorage blocked: it still loads again", `relTry({ noStorage: true }).then((x) => x.r === true && x.loads === 1 || JSON.stringify(x))`);
check("one at a time: a second update while the first waits for the page does nothing", `relTry({ twice: true }).then((x) =>
  x.r === true && x.second === false && x.loads === 1 && x.asked === 1 || JSON.stringify(x))`);
const rec = `const sent = [], asked = [];
  fetch = async (u, o) => { if (o && o.body) sent.push(JSON.parse(o.body)); return { status: 200, json: async () => reply(sent[sent.length - 1]) }; };`;
check("trust folder: sent only after a yes to a warning that names the folder, with only which favorite", `(chain = chain.then(async () => {
  ${rec}
  const reply = () => ({ ok: true, out: "on" });
  ask = async (o) => { asked.push(o.text); return false; };
  const e = { id4: "0007", tmux: "fresh-0007", cwd: "${HOME}/fresh", state: "waiting for trust" };
  await trustFolder(e);
  const no = sent.length === 0 && asked.length === 1 && asked[0].includes(" files in ~/fresh, ");
  ask = async () => true;
  await trustFolder(e);
  return no && sent.length === 1 && JSON.stringify(sent[0]) === '{"action":"trust","id":"0007","tmux":"fresh-0007"}';
}))`);
check("new: memory short asks to force it, sent forced only after a yes", `(chain = chain.then(async () => {
  ${rec}
  const reply = (b) => b.force_memory ? { ok: true, out: "made" } : { ok: false, error: "memory: 5.0% available, a start needs 20%" };
  ask = async () => false;
  await act({ action: "new", name: "x", path: "~/x", rc: false });
  const no = sent.length === 1 && !("force_memory" in sent[0]);
  sent.length = 0;
  ask = async () => true;
  await act({ action: "new", name: "x", path: "~/x", rc: false });
  return no && sent.length === 2 && !("force_memory" in sent[0]) && sent[1].force_memory === true && sent[1].path === "~/x";
}))`);
// The memory card's swap pill and line (a 10 GB swap; memory known unless said). In a pill a figure's
// own spaces no-break ( ), so it wraps only after SWAP or before its share.
const sw = (free, total = 10485760, mem = 33554432) => `JSON.stringify(swapView({ total_kb: ${mem}, swap_total_kb: ${total}, swap_free_kb: ${free} }))`;
const NO = { pill: "NO SWAP", hi: false, open: false, used: 0 };
check("swap: nearly full: amber, its sizes and share; its pop-over", `${sw(104858)} === JSON.stringify({ pill: "SWAP 9.9 / 10.0 GB (99%)", hi: true, open: true, used: 10380902 })`);
check("swap: a third used: grey", `${sw(6815744)} === JSON.stringify({ pill: "SWAP 3.5 / 10.0 GB (35%)", hi: false, open: true, used: 3670016 })`);
check("swap: used in MB, total in GB: both units", `JSON.parse(${sw(9961472)}).pill === "SWAP 512 MB / 10.0 GB (5%)"`);
check("swap: the pill breaks only after SWAP and before its share, never inside a figure", `JSON.stringify(JSON.parse(${sw(9961472)}).pill.split(/[  -​]/))
  === JSON.stringify(["SWAP", "512 MB / 10.0 GB", "(5%)"])`);
check("swap: amber from 90% (as shown, rounded): 90% and 89.5% amber, 89.4% grey", `JSON.parse(${sw(1048576)}).hi === true
  && JSON.parse(${sw(1101004)}).pill.endsWith(" (90%)") && JSON.parse(${sw(1101004)}).hi === true
  && JSON.parse(${sw(1111491)}).pill.endsWith(" (89%)") && JSON.parse(${sw(1111491)}).hi === false`);
check("swap: its pop-over once the pill shows 1 MB in use: 511 kB (0 MB) plain, 512 kB (1 MB) a button", `JSON.parse(${sw(10485760 - 511)}).open === false
  && JSON.parse(${sw(10485760 - 511)}).pill.startsWith("SWAP 0\u00a0MB") && JSON.parse(${sw(10485760 - 512)}).open === true
  && JSON.parse(${sw(10485760 - 512)}).pill.startsWith("SWAP 1\u00a0MB") && JSON.parse(${sw(10485760 - 512)}).used === 512`);
check("swap: all free: 0 MB, 0%, grey, plain", `${sw(10485760)} === JSON.stringify({ pill: "SWAP 0 MB / 10.0 GB (0%)", hi: false, open: false, used: 0 })`);
check("swap: more free than its total (a bad reading): 0%, never below", `JSON.parse(${sw(20000000)}).pill === "SWAP 0 MB / 10.0 GB (0%)"
  && JSON.parse(${sw(20000000)}).open === false`);
check("swap: a total near the float limit: 100%, never Infinity", `JSON.parse(${sw(0, 1e308)}).pill.endsWith(" (100%)")`);
check("swap: free below 0 (a bad reading): all used, never over 100%", `JSON.parse(${sw(-1048576)}).pill === "SWAP 10.0 / 10.0 GB (100%)"`);
check("swap: a total below 0 or not a number (a bad reading): NO SWAP, plain", `${sw(0, -10485760)} === JSON.stringify(${JSON.stringify(NO)})
  && ${sw(0, '"10485760"')} === JSON.stringify(${JSON.stringify(NO)}) && ${sw(0, "null")} === JSON.stringify(${JSON.stringify(NO)})`);
check("swap: none on the machine: NO SWAP, grey, plain", `${sw(0, 0)} === JSON.stringify(${JSON.stringify(NO)})`);
check("swap: memory itself unknown: no pill", `swapView({ total_kb: 0, swap_total_kb: 0, swap_free_kb: 0 }) === null`);
// Swap by whom (swapUse): you 300 MB, other users 0, the system 900 MB of 1.2 GB in use; your
// biggest in it: claude 210 MB, node 60 MB, python3 30 MB (as the server sends them, biggest first).
const SWAPW = "{ mine: [{ name: \"claude\", swap_kb: 215040 }, { name: \"node\", swap_kb: 61440 }, { name: \"python3\", swap_kb: 30720 }], mine_kb: 307200, users_kb: 0, system_kb: 921600 }";
const SV = "{ pill: \"\", hi: false, open: true, used: 1228800 }";
check("swap by whom: you, other users, the system as shown (adding up to swap in use as shown), your biggest in it",
  `JSON.stringify(swapUse({ top: { swap: ${SWAPW} } }, ${SV})) === JSON.stringify({
    who: [{ name: "You", kb: 307200, shown: "300 MB" }, { name: "Others", kb: 0, shown: "0 MB" }, { name: "System", kb: 921600, shown: "900 MB" }],
    mine: [{ name: "claude", swap_kb: 215040 }, { name: "node", swap_kb: 61440 }, { name: "python3", swap_kb: 30720 }] })`);
check("swap by whom: none while the pill is plain (0 MB, NO SWAP) or memory unknown", `swapUse({ top: { swap: ${SWAPW} } }, { pill: "", hi: false, open: false, used: 511 }) === null
  && swapUse({ top: { swap: ${SWAPW} } }, null) === null`);
check("swap by whom: an older server (no swap in top, no top), a figure below 0 or not a number, or no list: none", `[{}, { top: {} }, { top: { swap: null } },
  { top: { swap: { mine: [], mine_kb: 1, users_kb: -1, system_kb: 0 } } }, { top: { swap: { mine: [], mine_kb: "1", users_kb: 0, system_kb: 0 } } },
  { top: { swap: { mine: [], mine_kb: 1, users_kb: 0 } } }, { top: { swap: { mine_kb: 1, users_kb: 0, system_kb: 0 } } },
  { top: { swap: { mine: "x", mine_kb: 1, users_kb: 0, system_kb: 0 } } }].every((s) => swapUse(s, ${SV}) === null)`);
check("swap by whom: a process without a name or a size above 0 is left out of the list", `JSON.stringify(swapUse({ top: { swap: { mine_kb: 1, users_kb: 0, system_kb: 0,
  mine: [null, { name: 7, swap_kb: 9 }, { name: "a", swap_kb: 0 }, { name: "b", swap_kb: "9" }, { name: "c", swap_kb: NaN }, { name: "d", swap_kb: 2048 }] } } }, ${SV}).mine)
  === JSON.stringify([{ name: "d", swap_kb: 2048 }])`);
// The memory card drawn (drawMem) on stand-in elements, one state after another: what the swap
// pill, its pop-over's rows and the used/total by the label show after the last. Memory 26.0 of
// 32.0 GB used, a 10 GB swap; a state's swap by whom is SWAPW unless given (`swaps`, one per state).
const card = (frees, swaps = []) => `(() => {
  const els = {}, saved = document;
  const mk = () => { const e = { hidden: false, disabled: false, textContent: "", style: { setProperty() {} }, cls: new Set(), kids: [], attr: {} };
    e.classList = { toggle: (c, on) => (on ? e.cls.add(c) : e.cls.delete(c)) }; e.setAttribute = (k, v) => { e.attr[k] = v; };
    e.replaceChildren = (...k) => { e.kids = k; }; return e; };
  const text = (x) => x.text ?? (x.textContent || "") + (x.kids || []).map(text).join("|");
  document = { getElementById: (id) => els[id] || (els[id] = mk()), createTextNode: (t) => ({ text: t }),
    createElement: (tag) => { const e = { tag, kids: [] }; e.append = (c) => e.kids.push(c); return e; } };
  try {
    ${JSON.stringify(frees)}.forEach((f, i) => {
      const sw = ${JSON.stringify(swaps)}[i];
      drawMem({ favorites: [], on: 0, top: { mine: [], mine_kb: 1, users_kb: 0, system_kb: 0, swap: sw === undefined ? ${SWAPW} : sw },
        memory: f === "unknown" ? { total_kb: 0, avail_kb: 0, avail_pct: 0, warn: true }
        : { total_kb: 33554432, avail_kb: 6291456, avail_pct: 18.8, warn: false, swap_total_kb: f === "none" ? 0 : 10485760, swap_free_kb: f === "none" ? 0 : f } });
    });
  } finally { document = saved; }
  const w = els.swap, rows = (id) => (els[id] ? els[id].kids.map((r) => r.className + ":" + r.kids.map(text).join(" ") + (r.kids.length ? "" : r.textContent)) : null);
  return JSON.stringify({ hidden: w.hidden, pill: w.kids.map(text).join(""), chev: w.kids.slice(1).map((k) => k.className).join(), off: w.disabled,
    hi: w.cls.has("hi"), det: els["mem-det"].kids.map((k) => k.text ?? k.tag).join("|"), open: memPop, exp: w.attr["aria-expanded"] || null,
    who: rows("swap-who"), top: rows("swap-top") });
})()`;
const C = (frees, swaps) => `JSON.parse(${card(frees, swaps)})`;
check("swap card: nearly full: the pill shown and amber, a button with its arrow; the details memory's only", `(() => { const c = ${C([104858])};
  return c.hidden === false && c.pill === "SWAP 9.9 / 10.0 GB (99%)" && c.chev === "chev" && c.off === false && c.hi === true
    && c.det === "26.0 / 32.0 GB"; })()`);
check("swap card: its pop-over: by whom as three plain rows (no swatches), then your biggest in it", `(() => { const c = ${C([9256960])};
  return JSON.stringify([c.who, c.top]) === JSON.stringify([["proc:You 300 MB", "proc:Others 0 MB", "proc:System 900 MB"],
    ["proc:claude 210 MB", "proc:node 60 MB", "proc:python3 30 MB"]]) || JSON.stringify([c.who, c.top]); })()`);
check("swap card: none of yours in swap: the list says so", `JSON.stringify(${C([9256960], [{ mine: [], mine_kb: 0, users_kb: 0, system_kb: 1228800 }])}.top)
  === JSON.stringify(["proc none:None of yours is in swap."])`);
check("swap card: amber, then a third used: grey again", `${C([104858, 6815744])}.hi === false && ${C([104858, 6815744])}.pill === "SWAP 3.5 / 10.0 GB (35%)"`);
check("swap card: 0 MB in use: plain (off, no arrow); 1 MB: a button again", `(() => { const a = ${C([10485760 - 511])}, b = ${C([10485760 - 511, 10485760 - 512])};
  return a.off === true && a.chev === "" && a.pill === "SWAP 0 MB / 10.0 GB (0%)" && b.off === false && b.chev === "chev"; })()`);
check("swap card: no swap: NO SWAP, plain", `(() => { const c = ${C(["none"])};
  return c.hidden === false && c.pill === "NO SWAP" && c.off === true && c.chev === "" && c.hi === false && c.det === "26.0 / 32.0 GB"; })()`);
check("swap card: an older server (no swap by whom): the pill plain, as before", `(() => { const c = ${C([104858], [null])}; return c.off === true && c.chev === "" && c.hi === true; })()`);
check("swap card: shown, then memory unknown: the pill hidden (and off)", `(() => { const c = ${C([104858, "unknown"])}; return c.hidden === true && c.off === true; })()`);
check("swap card: its pop-over open, then swap at 0 MB: closed, its pill no longer expanded; open with swap in use: stays open", `(() => {
  memPop = "swap";
  try { const a = ${C([104858, 10485760])}; memPop = "swap"; const b = ${C([104858])};
    return a.open === null && a.exp === "false" && b.open === "swap"; } finally { memPop = null; } })()`);
check("memory card: high memory: the card's own class high, never warn (the notes' amber style); off again below", `(() => {
  const els = {}, saved = document;
  const mk = () => { const e = { hidden: false, textContent: "", style: {}, cls: new Set() };
    e.classList = { toggle: (c, on) => (on ? e.cls.add(c) : e.cls.delete(c)) }; e.replaceChildren = () => {}; return e; };
  document = { getElementById: (id) => els[id] || (els[id] = mk()), createTextNode: (t) => ({ text: t }) };
  const st = (warn) => ({ favorites: [], on: 0, memory: { total_kb: 33554432, avail_kb: 3355443, avail_pct: warn ? 10 : 20, warn,
    swap_total_kb: 0, swap_free_kb: 0 } });
  try {
    drawMem(st(true)); const high = [...els.mem.cls].join();
    drawMem(st(false)); return high === "high" && els.mem.cls.size === 0;
  } finally { document = saved; }
})()`);
// Memory in use by whom (useView), and the card's bar and key drawn from it (drawMem): you 5.0 GB,
// other users 12.1 GB (an estimate), the system 10.3 GB, of 32 GB.
const TOP = "{ mine_kb: 5242880, users_kb: 12687769, system_kb: 10800333 }";
check("memory by whom: you, other users (an estimate), the system: kB and the figure shown", `JSON.stringify(useView({ memory: { total_kb: 33554432, avail_kb: 4823450 }, top: ${TOP} }))
  === JSON.stringify([{ k: "you", name: "You", end: "", kb: 5242880, shown: "5.0 GB" },
    { k: "users", name: "Others", end: "", kb: 12687769, shown: "12.1 GB" },
    { k: "sys", name: "Sys", end: "tem", kb: 10800333, shown: "10.3 GB" }])`);
// shares: parts of what is in use, shown so they add up to it as shown (GB: x tenths of a GB in kB).
const GB = (x) => Math.round(x * 104857.6);
check("shares: rounded each on its own 5.1 + 12.4 + 10.1 = 27.6, not the 27.5 shown: the tenth over goes from the smallest fraction",
  `JSON.stringify(shares([${GB(50.8)}, ${GB(123.7)}, ${GB(100.5)}], ${GB(50.8) + GB(123.7) + GB(100.5)})) === JSON.stringify(["5.1 GB", "12.4 GB", "10.0 GB"])`);
check("shares: rounded each on its own 1.4 + 1.4 + 1.4 = 4.2, not the 4.1 shown: the tenth over goes from the smallest fraction",
  `JSON.stringify(shares([${GB(13.6)}, ${GB(13.7)}, ${GB(13.8)}], ${GB(13.6) + GB(13.7) + GB(13.8)})) === JSON.stringify(["1.3 GB", "1.4 GB", "1.4 GB"])`);
check("shares: under 1.0 GB in MB, 1.0 GB as GB, also 0.96 GB rounded up to 1.0 (not 983 MB)", `JSON.stringify(shares([524288, 1048576, 0], 1572864)) === JSON.stringify(["512 MB", "1.0 GB", "0 MB"])
  && JSON.stringify(shares([1006633], 1006633)) === JSON.stringify(["1.0 GB"])`);
check("shares: parts above what is in use, or far below it (a bad reading): each rounded on its own",
  `JSON.stringify(shares([${GB(30.6)}, ${GB(10.6)}], 1048576)) === JSON.stringify(["3.1 GB", "1.1 GB"])
  && JSON.stringify(shares([1048576, 1048576, 1048576], 4194304)) === JSON.stringify(["1.0 GB", "1.0 GB", "1.0 GB"])`);
check("memory by whom: unknown memory, an older server (others_kb), no top, or a figure below 0 or not a number: none", `useView({ memory: { total_kb: 0 }, top: ${TOP} }) === null
  && useView({ memory: { total_kb: 1 }, top: { mine_kb: 1, others_kb: 2 } }) === null && useView({ memory: { total_kb: 1 } }) === null
  && useView({ memory: { total_kb: 1 }, top: { mine_kb: 1, users_kb: -1, system_kb: 0 } }) === null
  && useView({ memory: { total_kb: 1 }, top: { mine_kb: 1, users_kb: "2", system_kb: 0 } }) === null`);
const byWhom = (...states) => `(() => {
  const els = {}, saved = document;
  const mk = () => { const e = { hidden: false, textContent: "", style: { setProperty() {} }, cls: new Set(), kids: [],
    get firstElementChild() { return this.kids[0]; } };
    e.classList = { toggle: (c, on) => (on ? e.cls.add(c) : e.cls.delete(c)) };
    e.replaceChildren = (...k) => { e.kids = k; }; return e; };
  document = { getElementById: (id) => els[id] || (els[id] = mk()), createTextNode: (t) => ({ text: t }),
    createElement: (tag) => { const e = { tag, kids: [] }; e.append = (c) => e.kids.push(c); return e; } };
  try {
    for (const top of [${states.join(", ")}])
      drawMem({ favorites: [], on: 0, top, memory: top === "unknown" ? { total_kb: 0, avail_kb: 0, avail_pct: 0, warn: false }
        : { total_kb: 33554432, avail_kb: 4823831, avail_pct: 14.4, warn: true, swap_total_kb: 0, swap_free_kb: 0 } });
  } finally { document = saved; }
  return JSON.stringify({ grow: ["you", "users", "sys"].map((k) => els["mem-" + k].style.flexGrow).join(),
    key: els["mem-key"].hidden ? null : els["mem-key"].kids.map((k) => k.className + ":" + k.kids.map((c) => c.text ?? "[" + c.textContent + "]").join("")).join("|"),
    pop: els["mem-top"].hidden });
})()`;
check("memory card: the bar's three shades as wide as each share; the key names each with its figure", `${byWhom(TOP)} === JSON.stringify({
  grow: "5242880,12687769,10800333", key: "k-you:You 5.0 GB|k-users:Others 12.1 GB|k-sys:Sys[tem] 10.3 GB|chev:", pop: true })`);
check("memory card: a share of 0 shows 0 MB; then memory unknown: no key, the used part one shade", `JSON.parse(${byWhom("{ mine_kb: 1048576, users_kb: 0, system_kb: 0 }")}).key
  === "k-you:You 1.0 GB|k-users:Others 0 MB|k-sys:Sys[tem] 0 MB|chev:"
  && ${byWhom(TOP, '"unknown"')} === JSON.stringify({ grow: "1,0,0", key: null, pop: true })`);
// fitKey on a stand-in key whose items sit at the given heights in full (System), all level when
// short (Sys): its last lower than its first (wrapped): short; level: not; and measured in full,
// whatever it was before (short already, still too long: short).
const fit = (tops, before) => `(() => {
  const saved = document, cls = new Set(${JSON.stringify(before)});
  const key = { hidden: false, children: ${JSON.stringify(tops)}.map((t) => ({ get offsetTop() { return cls.has("short") ? 0 : t; } })),
    classList: { remove: (c) => cls.delete(c), toggle: (c, on) => (on ? cls.add(c) : cls.delete(c)) } };
  document = { getElementById: () => key };
  try { fitKey(); } finally { document = saved; }
  return [...cls].join();
})()`;
check("memory key: wrapped: Sys; on one line: System; wrapped before, one line now: System again", `${fit([0, 0, 18], [])} === "short"
  && ${fit([0, 0, 0], [])} === "" && ${fit([0, 0, 0], ["short"])} === "" && ${fit([0, 0, 18], ["short"])} === "short"`);
// The memory card's pop-overs (setMemPop, toggleMemPop, placePops, memPopClick, memPopKey) on stand-ins:
// the card (its width), the key (a button: its place in the card, its first part You's place in it),
// the i (its place), the swap pill (its place; off: plain), the three pop-overs (their widths). Each run
// starts with none open; `steps` runs inside; returns `look` (JSON).
const popRig = (steps, look, geo = {}) => `(() => {
  const saved = document, g = Object.assign({ card: 358, keyLeft: 8, youLeft: 8, keyTop: 120, keyH: 20, popW: 240, parts: 4, keyHidden: false,
    iLeft: 168, noteW: 260, swLeft: 16, swTop: 146, swH: 19, swOff: false, swHidden: false }, ${JSON.stringify(geo)});
  const attrs = (e) => { e.attr = {}; e.setAttribute = (k, v) => { e.attr[k] = v; }; e.getAttribute = (k) => (k in e.attr ? e.attr[k] : null);
    e.focused = 0; e.focus = () => { e.focused++; }; e.setAttribute("aria-expanded", "false"); return e; };
  const you = { offsetLeft: g.youLeft };
  const key = attrs({ hidden: g.keyHidden, offsetLeft: g.keyLeft, offsetTop: g.keyTop, offsetHeight: g.keyH, get firstElementChild() { return g.parts ? you : null; } });
  const about = attrs({ hidden: false, offsetLeft: g.iLeft, offsetWidth: 18, offsetTop: 0, offsetHeight: 18 });
  const pane = (w) => ({ hidden: true, offsetWidth: w, style: { vars: {}, setProperty(k, v) { this.vars[k] = v; } } });
  const swb = attrs({ hidden: g.swHidden, disabled: g.swOff, offsetLeft: g.swLeft, offsetWidth: 150, offsetTop: g.swTop, offsetHeight: g.swH });
  const pop = pane(g.popW), note = pane(g.noteW), swp = pane(240);
  const els = { mem: { clientWidth: g.card }, "mem-key": key, "mem-top": pop, "mem-about": about, "mem-note": note, swap: swb, "mem-swap": swp };
  document = { getElementById: (id) => els[id] };
  const inside = { closest: (s) => (s === "#mem-top, #mem-key, #mem-note, #mem-about, #mem-swap, #swap" ? pop : null) }, elsewhere = { closest: () => null };
  try { memPop = null; ${steps}; return JSON.stringify(${look}); } finally { memPop = null; document = saved; }
})()`;
const popState = `{ open: memPop, top: !pop.hidden, note: !note.hidden, swap: !swp.hidden, key: key.getAttribute("aria-expanded"),
  i: about.getAttribute("aria-expanded"), sw: swb.getAttribute("aria-expanded") }`;
const shut = { open: null, top: false, note: false, swap: false, key: "false", i: "false", sw: "false" };
const topOpen = { open: "top", top: true, note: false, swap: false, key: "true", i: "false", sw: "false" };
const noteOpen = { open: "note", top: false, note: true, swap: false, key: "false", i: "true", sw: "false" };
const swapOpen = { open: "swap", top: false, note: false, swap: true, key: "false", i: "false", sw: "true" };
const geoOf = (w) => `{ left: ${w}.style.left, top: ${w}.style.top, arrow: ${w}.style.vars["--arrow"] }`;
check("pop-over: the key opens your biggest in RAM under it (10px below: the arrow's tip clear of it), its arrow at You; a phone: kept 8px in from the card's left",
  `${popRig('toggleMemPop("top")', `[${popState}, ${geoOf("pop")}]`)} === JSON.stringify([${JSON.stringify(topOpen)}, { left: "8px", top: "150px", arrow: "12px" }])`);
check("pop-over: a computer (the key on the right): from 10px left of You, its arrow at You (You's place in the key added to the key's)",
  `${popRig('toggleMemPop("top")', geoOf("pop"), { card: 1053, keyLeft: 732 })} === JSON.stringify({ left: "730px", top: "150px", arrow: "14px" })`);
check("pop-over: never past the card's right edge (8px in), the arrow still at You",
  `${popRig('toggleMemPop("top")', geoOf("pop"), { card: 1053, keyLeft: 992 })} === JSON.stringify({ left: "805px", top: "150px", arrow: "199px" })`);
check("pop-over: the i opens the note under it, its arrow at the i's middle; a phone: moved left to stay in the card",
  `${popRig('toggleMemPop("note")', `[${popState}, ${geoOf("note")}]`)} === JSON.stringify([${JSON.stringify(noteOpen)}, { left: "90px", top: "28px", arrow: "81px" }])
  && ${popRig('toggleMemPop("note")', geoOf("note"), { card: 1053 })} === JSON.stringify({ left: "157px", top: "28px", arrow: "14px" })`);
check("pop-over: one at a time: the key while the note is open swaps them, and back; its own button again closes it",
  `${popRig('toggleMemPop("note"); toggleMemPop("top")', popState)} === JSON.stringify(${JSON.stringify(topOpen)})
  && ${popRig('toggleMemPop("top"); toggleMemPop("note")', popState)} === JSON.stringify(${JSON.stringify(noteOpen)})
  && ${popRig('toggleMemPop("top"); toggleMemPop("top")', popState)} === JSON.stringify(${JSON.stringify(shut)})
  && ${popRig('toggleMemPop("note"); toggleMemPop("note")', popState)} === JSON.stringify(${JSON.stringify(shut)})`);
check("pop-over: open, but no key (memory unknown) or a key with no parts: not shown",
  `JSON.parse(${popRig('toggleMemPop("top")', popState, { keyHidden: true })}).top === false && JSON.parse(${popRig('toggleMemPop("top")', popState, { parts: 0 })}).top === false`);
check("pop-over: a click inside one or on a button leaves it open; anywhere else closes it",
  `${popRig('toggleMemPop("top"); memPopClick({ target: inside })', popState)} === JSON.stringify(${JSON.stringify(topOpen)})
  && ${popRig('toggleMemPop("note"); memPopClick({ target: inside })', popState)} === JSON.stringify(${JSON.stringify(noteOpen)})
  && ${popRig('toggleMemPop("top"); memPopClick({ target: elsewhere })', popState)} === JSON.stringify(${JSON.stringify(shut)})
  && ${popRig('toggleMemPop("note"); memPopClick({ target: elsewhere })', popState)} === JSON.stringify(${JSON.stringify(shut)})`);
check("pop-over: a click with no target, or one without closest(): closes it, no error",
  `${popRig('toggleMemPop("top"); memPopClick({ target: null })', popState)} === JSON.stringify(${JSON.stringify(shut)})
  && ${popRig('toggleMemPop("top"); memPopClick({ target: {} })', popState)} === JSON.stringify(${JSON.stringify(shut)})`);
check("pop-over: a click while none is open changes nothing", `${popRig("memPopClick({ target: elsewhere })", popState)} === JSON.stringify(${JSON.stringify(shut)})`);
check("pop-over: Esc closes the open one, the keyboard back on its own button; another key, nothing; Esc with none open: the focus left alone",
  `${popRig('toggleMemPop("top"); memPopKey({ key: "Escape" })', `[${popState}, key.focused, about.focused]`)} === JSON.stringify([${JSON.stringify(shut)}, 1, 0])
  && ${popRig('toggleMemPop("note"); memPopKey({ key: "Escape" })', `[${popState}, key.focused, about.focused]`)} === JSON.stringify([${JSON.stringify(shut)}, 0, 1])
  && ${popRig('toggleMemPop("top"); memPopKey({ key: "Enter" })', popState)} === JSON.stringify(${JSON.stringify(topOpen)})
  && ${popRig('memPopKey({ key: "Escape" })', "[key.focused, about.focused]")} === "[0,0]"`);
check("pop-over: the swap pill opens swap by whom under it (10px below), its arrow 24px into the pill (by its SWAP); kept in the card",
  `${popRig('toggleMemPop("swap")', `[${popState}, ${geoOf("swp")}]`)} === JSON.stringify([${JSON.stringify(swapOpen)}, { left: "20px", top: "175px", arrow: "14px" }])
  && ${popRig('toggleMemPop("swap")', geoOf("swp"), { card: 1053, swLeft: 900 })} === JSON.stringify({ left: "805px", top: "175px", arrow: "113px" })`);
check("pop-over: the swap one with the others, one at a time; its own pill again closes it",
  `${popRig('toggleMemPop("top"); toggleMemPop("swap")', popState)} === JSON.stringify(${JSON.stringify(swapOpen)})
  && ${popRig('toggleMemPop("swap"); toggleMemPop("note")', popState)} === JSON.stringify(${JSON.stringify(noteOpen)})
  && ${popRig('toggleMemPop("swap"); toggleMemPop("swap")', popState)} === JSON.stringify(${JSON.stringify(shut)})`);
check("pop-over: the swap pill plain (off) or hidden: its pop-over not shown, even if asked",
  `JSON.parse(${popRig('toggleMemPop("swap")', popState, { swOff: true })}).swap === false && JSON.parse(${popRig('toggleMemPop("swap")', popState, { swHidden: true })}).swap === false`);
check("pop-over: the swap one: a click inside it or on its pill leaves it open, elsewhere closes it; Esc closes it, the keyboard back on the pill",
  `${popRig('toggleMemPop("swap"); memPopClick({ target: inside })', popState)} === JSON.stringify(${JSON.stringify(swapOpen)})
  && ${popRig('toggleMemPop("swap"); memPopClick({ target: elsewhere })', popState)} === JSON.stringify(${JSON.stringify(shut)})
  && ${popRig('toggleMemPop("swap"); memPopKey({ key: "Escape" })', `[${popState}, swb.focused, key.focused]`)} === JSON.stringify([${JSON.stringify(shut)}, 1, 0])`);
check("pop-over: open stays open through a redraw; memory unknown hides it; known again shows it",
  `JSON.parse(${byWhom(TOP)}).pop === true && (() => { memPop = "top"; try { return JSON.parse(${byWhom(TOP)}).pop === false
    && JSON.parse(${byWhom(TOP, '"unknown"')}).pop === true && JSON.parse(${byWhom('"unknown"', TOP)}).pop === false; } finally { memPop = null; } })()`);
// The On header: the memory its favorites use (1.0 + 2.4 GB on; 5 GB off; 4 GB needing attention).
const ON = `[{ state: "on", status: "idle", claudes: 1, mem_kb: 1048576 }, { state: "on", status: "busy", claudes: 1, mem_kb: 2516582 },
  { state: "off", mem_kb: 5242880 }, { state: "duplicate", mem_kb: 4194304 }, { state: "on", status: "idle", claudes: 1 }]`;
check("on header: the memory of the favorites listed under On only (not Off, not Needs attention)", `onUse(${ON}) === "3.4 GB"`);
check("on header: none known, or none listed: no figure", `onUse([{ state: "on", status: "idle", claudes: 1 }]) === "" && onUse([]) === ""`);
check("on header: the Off chip: On lists nothing, so no figure", `(() => { filter = "off"; try { return onUse(${ON}) === ""; } finally { filter = "all"; } })()`);
// The chips and the filter count a favorite where its section lists it: one asctl is starting or
// restarting under On, one it is turning off under Off (two starts once showed On 13 next to "On 11").
const MARKED = `[{ state: "on", status: "idle", claudes: 1 }, { state: "off" }, { state: "tmux up, claude ended", mark: "starting" },
  { state: "off", mark: "restarting" }, { state: "on", status: "idle", claudes: 1, mark: "stopping" }]`;
check("chips and filter: a favorite asctl is starting or restarting is On, one it is turning off Off, as their sections list them", `(() => {
  const F = ${MARKED}, by = (k) => { filter = k; try { return F.map(shown).join(); } finally { filter = "all"; } };
  return JSON.stringify(counts(F)) === '{"all":5,"on":3,"off":2}' && F.map((e) => look(e).group).join() === "on,off,on,on,off"
    && by("on") === "true,false,true,true,false" && by("off") === "false,true,false,false,true" && by("all") === "true,true,true,true,true";
})()`);
check("on header: the figure after the count; no note, no third part", `(() => {
  const saved = document;
  document = { createElement: (tag) => { const e = { tag, kids: [] }; e.append = (c) => e.kids.push(c); return e; } };
  try {
    const h = section("On", "", [{}], "3.4 GB")[0], bare = section("On", "", [{}], "")[0];
    return h.textContent === "On" && h.kids.map((k) => k.className + ":" + k.textContent).join() === "pill :1,use:3.4 GB"
      && bare.kids.length === 1;
  } finally { document = saved; }
})()`);
// Settings: the start limit from the state (asc/memory.py's LIMITS, % used; anything else: 80).
check("start limit: each of 60 to 85 by 5 as saved; anything else (62, 90, 55, a string, 70.5, true, null, none, no state): 80", `(() => {
  const was = S, at = (v) => { S = { settings: { start_limit: v } }; return startLimit(); };
  try {
    return [60, 65, 70, 75, 80, 85].every((v) => at(v) === v) && [62, 90, 55, 0, -80, "70", 70.5, true, null, undefined].every((v) => at(v) === 80)
      && (S = { settings: null }, startLimit() === 80) && (S = {}, startLimit() === 80) && (S = null, startLimit() === 80);
  } finally { S = was; }
})()`);
check("start limit: boot's words name it", `(() => { const was = S; S = { settings: { start_limit: 65 } };
  try { return bootWhy("memory: watched for under 30 s") === "Starts once memory has stayed under 65% used for 30 s."; } finally { S = was; } })()`);
check("new session: Remote control on unless turned off", `newForm.rc === true`);
// Back (backFrom): the page at HERE, opened by another app; yes(ref) when it shows, giving that origin.
run(`var HERE = new URL("https://node.example.test:8585/"), APP = () => true;
var back = (ref, app = APP, depth = 2) => backFrom(ref, HERE, app, depth);`);
check("back: from another port of this host: its origin, its host:port (any path, query or login dropped)", `[
  ["https://node.example.test/", "https://node.example.test", "node.example.test"],
  ["https://node.example.test:8484/x/y?z=1#w", "https://node.example.test:8484", "node.example.test:8484"],
  ["https://" + ["u", "p"].join(":") + "@NODE.example.test:3002/", "https://node.example.test:3002", "node.example.test:3002"],  // a login in it: put together, as HOME
].every(([r, o, h]) => { const f = back(r); return !!f && f.origin === o && f.host === h && f.origin + "/" === o + "/"; })`);
check("back: none from this page itself (a reload), another host, a host that only starts or ends like it, another scheme", `[
  "https://node.example.test:8585/", "https://node.example.test:8585/x?y",
  "https://other.example.test:8484/", "https://node.example.test.evil.test:8484/", "https://evil-node.example.test/",
  "https://example.test:8484/", "http://node.example.test:8484/", "http://node.example.test:8585/",
].every((r) => back(r) === null)`);
check("back: none with no referrer or one that is no URL", `["", "not a url", "/x", "about:blank", null, undefined].every((r) => back(r) === null)`);
check("back: only in an installed app's window, with somewhere to go back to (2 entries: yes, 1: no)", `(() => { const R = "https://node.example.test:8484/";
  return back(R, () => false) === null && back(R, APP, 1) === null && back(R, APP, 0) === null && back(R, APP, 2) !== null && back(R, APP, 7) !== null; })()`);
check("back: the window is asked only once the referrer passes", `(() => { let n = 0; const c = () => (n++, true);
  return back("https://other.example.test/", c) === null && back("", c) === null && back("https://node.example.test:8585/", c) === null && n === 0
    && back("https://node.example.test/", c) !== null && n === 1; })()`);
// backLink on stand-ins: the document (its referrer and #back), location, history and the window's mode.
const backAt = (ref, o = {}) => `(() => {
  const saved = { document, location, history, window, navigator }, b = { hidden: true, href: "#", title: "", on: {} };
  b.addEventListener = (k, f) => { b.on[k] = f; };
  let backs = 0, asked = "";
  document = { referrer: ${JSON.stringify(ref)}, getElementById: (id) => (id === "back" ? b : null) };
  location = new URL("https://node.example.test:8585/");
  history = { length: ${o.depth ?? 2}, back: () => { backs++; } };
  window = { matchMedia: (q) => { asked = q; return { matches: ${JSON.stringify(o.matches ?? true)} }; } };
  navigator = { standalone: ${JSON.stringify(o.ios ?? false)} };
  try {
    backLink();
    let prevented = 0; if (b.on.click) b.on.click({ preventDefault: () => { prevented++; } });
    return { hidden: b.hidden, href: b.href, title: b.title, click: !!b.on.click, backs, prevented, asked };
  } finally { ({ document, location, history, window, navigator } = saved); }
})()`;
const R84 = "https://node.example.test:8484/apps?x=1";
check("back link: shown in the installed app: href that app's root, titled, a tap goes back once (the link itself not followed)",
  `(() => { const r = ${backAt(R84)}; return r.hidden === false && r.href === "https://node.example.test:8484/" && r.title === "Back to node.example.test:8484"
  && r.click && r.backs === 1 && r.prevented === 1 && r.asked === "(display-mode: standalone)"; })()`);
check("back link: an iPhone's home-screen app (navigator.standalone) too", `(() => { const r = ${backAt(R84, { matches: false, ios: true })}; return r.hidden === false && r.backs === 1; })()`);
check("back link: hidden, nothing wired, in a browser tab, a first page, from this page, from another host, or a mode that is only truthy",
  `[${backAt(R84, { matches: false })}, ${backAt(R84, { depth: 1 })}, ${backAt("https://node.example.test:8585/")},
    ${backAt("https://other.example.test:8484/")}, ${backAt("")}, ${backAt(R84, { matches: "yes", ios: 1 })}]
  .every((r) => r.hidden === true && r.href === "#" && r.title === "" && !r.click && r.backs === 0)`);
// The orange mark: drawn at the start limit (drawMem on stand-ins, as the memory card checks above).
const markAt = (v) => `(() => {
  const els = {}, saved = document, was = S;
  const mk = () => { const e = { hidden: false, textContent: "", style: { setProperty() {} }, kids: [], get firstElementChild() { return this.kids[0]; } };
    e.classList = { toggle() {} }; e.replaceChildren = (...k) => { e.kids = k; }; return e; };
  document = { getElementById: (id) => els[id] || (els[id] = mk()), createTextNode: (t) => ({ text: t }),
    createElement: (tag) => { const e = { tag, kids: [] }; e.append = (c) => e.kids.push(c); return e; } };
  S = { settings: { start_limit: ${JSON.stringify(v)} } };
  try { drawMem({ favorites: [], on: 0, top: ${TOP}, memory: { total_kb: 33554432, avail_kb: 4823831, avail_pct: 14.4, warn: true, swap_total_kb: 0, swap_free_kb: 0 } }); }
  finally { document = saved; S = was; }
  return els["mem-gate"].style.left;
})()`;
check("the orange mark at the start limit: 60, 85; a bad one at 80", `${markAt(60)} === "60%" && ${markAt(85)} === "85%" && ${markAt(90)} === "80%" && ${markAt("70")} === "80%"`);
// The Settings sheet on a small stand-in DOM: elements with classes, children, attributes,
// listeners and focus; closest() and querySelector(All) for the few selectors the sheet uses.
// settingsRig(body): the sheet opened (S.settings: start_limit 70, auto-restart off), then body
// runs (async) with lim (the slider), out (its figure), go(type) (an event on it), sent (what
// act sent) and reply (what the server answers); returns body's result. One at a time (chain).
run(`var settingsRig = (body) => (chain = chain.then(async () => {
  const saved = document, all = [], wasS = S, wasFetch = fetch;
  const has = (e, c) => (" " + e.className + " ").includes(" " + c + " ");
  const under = (e, ok) => { const out = []; const walk = (x) => { for (const k of x.kids) { if (ok(k)) out.push(k); walk(k); } }; walk(e); return out; };
  const match = (sel) => sel === "[role=switch]" ? (e) => e.attrs.role === "switch"
    : sel.includes(" ") ? ((c, tag) => (e) => e.tag === tag.toUpperCase() && (() => { for (let p = e.parent; p; p = p.parent) if (has(p, c)) return true; return false; })())(...sel.slice(1).split(" "))
    : (e) => has(e, sel.slice(1));
  const mk = (tag) => {
    const e = { tag: tag.toUpperCase(), kids: [], parent: null, attrs: {}, on: {}, style: {}, dataset: {}, textContent: "", className: "", disabled: false, isConnected: true };
    e.append = (...cs) => { for (const c of cs) { e.kids.push(c); c.parent = e; } };
    e.replaceChildren = (...cs) => { e.kids = []; e.append(...cs); };
    e.setAttribute = (k, v) => { e.attrs[k] = String(v); }; e.getAttribute = (k) => e.attrs[k] ?? null;
    e.addEventListener = (k, f) => { e.on[k] = f; };
    e.classList = { toggle: (c, on) => { const s = new Set(e.className.split(" ").filter(Boolean)); on ? s.add(c) : s.delete(c); e.className = [...s].join(" "); },
      contains: (c) => has(e, c) };
    e.closest = (sel) => { for (let x = e; x; x = x.parent) if (match(sel)(x)) return x; return null; };
    e.querySelector = (sel) => under(e, match(sel))[0] || null; e.querySelectorAll = (sel) => under(e, match(sel));
    e.focus = () => { doc.activeElement = e; };
    e.contains = (x) => x === e || under(e, (k) => k === x).length > 0;
    Object.defineProperty(e, "children", { get: () => e.kids });
    all.push(e); return e;
  };
  const body0 = mk("body"), sheet = mk("div"); sheet.id = "sheet";
  const doc = { activeElement: body0, body: body0, createElement: mk, createTextNode: (t) => ({ text: t }),
    getElementById: (id) => all.find((e) => e.id === id && (e === sheet || under(sheet, (k) => k === e).length)) || saved.getElementById(id) };
  document = doc;
  const sent = [], answer = { reply: { ok: true, out: "done" } };
  fetch = async (u, o) => { if (o && o.body) sent.push(JSON.parse(o.body)); return { status: 200, json: async () => answer.reply }; };
  S = { settings: { start_limit: 70, auto_restart: false } };
  sheetOf = { kind: "settings", key: "settings" }; sheetSig = ""; limDrag = false;
  try {
    renderSheet();
    const lim = $("lim"), out = lim.closest(".lim").querySelector(".v");
    const go = async (type, v) => { if (v !== undefined) lim.value = String(v); await lim.on[type](); };
    return await body({ lim, out, go, sent, answer, sheet, doc });
  } finally { document = saved; S = wasS; fetch = wasFetch; sheetOf = null; sheetSig = ""; limDrag = false; pending.delete("start_limit"); pending.delete("auto_restart"); }
}))`);
const rig = (code) => `settingsRig(async ({ lim, out, go, sent, answer, sheet, doc }) => { ${code} })`;
const labels = `lim.closest(".lim").querySelectorAll(".lbls span")`;
check("settings sheet: the slider at the saved value (70), its figure, 60 to 85 by 5, the label at 70 bold, default under 80 alone, said as 70%",
  rig(`const ls = ${labels};
  return lim.value === "70" && lim.min === "60" && lim.max === "85" && lim.step === "5" && lim.type === "range" && out.textContent === "70%"
    && ls.map((s) => [s.textContent, ...s.kids.map((k) => k.textContent)].join("/")).join() === "60,65,70,75,80/default,85"
    && ls.filter((s) => s.classList.contains("on")).map((s) => s.dataset.v).join() === "70"
    && ls.map((s) => s.style.left).join() === "0%,20%,40%,60%,80%,100%"
    && lim.getAttribute("aria-valuetext") === "70%" && lim.getAttribute("aria-label") === "Start limit, % of memory used";`));
check("settings sheet: moved: the figure, the bold label and what is said follow; nothing sent until let go; at 80 said as default",
  rig(`await go("input", 65); const a = out.textContent === "65%" && ${labels}.filter((s) => s.classList.contains("on")).map((s) => s.dataset.v).join() === "65"
    && lim.getAttribute("aria-valuetext") === "65%" && sent.length === 0;
  await go("input", 80); return a && lim.getAttribute("aria-valuetext") === "80% (default)" && out.textContent === "80%" && sent.length === 0;`));
check("settings sheet: let go on a new value: sent once, the value as a number; then it shows the saved one",
  rig(`await go("input", 85); const p = go("change"); const busy = lim.disabled === true; S = { settings: { start_limit: 85 } }; await p;
  return busy && JSON.stringify(sent) === '[{"action":"start_limit","id":"start_limit","pct":85}]' && lim.value === "85" && lim.disabled === false && out.textContent === "85%";`));
check("settings sheet: let go on the saved value (moved and back): nothing sent", rig(`await go("input", 75); await go("input", 70); await go("change"); return sent.length === 0 && lim.value === "70";`));
check("settings sheet: Keep conversations last in it, drawn from the state (not known: Can't tell, its chips off)",
  rig(`const k = $("keep"), chips = k.querySelector(".chips").kids, opts = sheet.kids.find((x) => x.className === "opts");
  return opts.kids[opts.kids.length - 1] === k && k.querySelector(".v").textContent === "Can't tell" && chips.length === 5 && chips.every((c) => c.disabled);`));
check("settings sheet: refused: back to the saved value",
  rig(`answer.reply = { ok: false, error: "start limit: no" }; await go("input", 60); await go("change"); return sent.length === 1 && lim.value === "70" && out.textContent === "70%";`));
check("settings sheet: a redraw while it is being moved leaves it; after let go it follows the state",
  rig(`await go("input", 85); S = { settings: { start_limit: 60 } }; syncSettings(); const kept = lim.value === "85" && out.textContent === "85%";
  limDrag = false; syncSettings(); return kept && lim.value === "60" && out.textContent === "60%";`));
check("settings sheet: while a save runs: disabled, and a redraw does not move it",
  rig(`pending.add("start_limit"); S = { settings: { start_limit: 60 } }; syncSettings(); const a = lim.disabled === true && lim.value === "70";
  pending.delete("start_limit"); syncSettings(); return a && lim.disabled === false && lim.value === "60";`));
check("settings sheet: a keyboard's save gives the focus back to the slider (disabled meanwhile, which drops it)",
  rig(`lim.focus(); doc.activeElement = doc.body; await go("input", 75); await go("change"); return doc.activeElement === lim;`));
check("settings sheet: the auto-restart switch follows the state, off while its save runs",
  rig(`const b = sheet.querySelector("[role=switch]"); const a = b.getAttribute("aria-checked") === "false";
  S = { settings: { auto_restart: true } }; syncSettings(); const c = b.getAttribute("aria-checked") === "true" && b.disabled === false;
  pending.add("auto_restart"); syncSettings(); return a && c && b.disabled === true;`));
check("settings sheet: drawn once; a redraw keeps the same slider", rig(`renderSheet(); return $("lim") === lim;`));
// Last, and only once every other check has settled: it stubs ask and act, which they use too.
check("Claude Code's cleanup in a sheet: deleted: On not pressable, why in red with Start a new conversation, which asks, then on with new; from 7 days before: why and the date in amber; its date always, its Status says deleted", `(async () => {
  await Promise.allSettled(LATER.slice());
  const d = document, k = S.keep, keep = { ask, act }, asked = [], sent = [], all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {},
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { this.on = f; } });
  const now = Math.floor(Date.now() / 1000), at = now + 5 * 86400 - 100;
  const e = { id4: "0014", name: "g", tmux: "g-0014", cwd: "${HOME}/g", state: "off", last_off: now - 3600, rc: false, resurrect: false };
  let gone, soon, dflt, later;
  document = { createElement: mk, createElementNS: (ns, tag) => mk(tag) };
  try {
    S.keep = { days: 90, where: "your settings" };
    gone = favSheet(Object.assign({}, e, { gone: true })).flatMap(all);
    soon = favSheet(Object.assign({}, e, { delete_at: at })).flatMap(all);
    later = favSheet(Object.assign({}, e, { delete_at: now + 20 * 86400 })).flatMap(all);
    S.keep = { days: 30, where: "the default" };
    dflt = favSheet(Object.assign({}, e, { delete_at: at })).flatMap(all);
  } finally { document = d; S.keep = k; }
  const pw = (xs) => xs.find((y) => y.tag === "button" && y.className.split(" ").includes("pw"));
  const box = gone.find((y) => y.className === "warn bad"), b = box.kids.find((y) => y.tag === "button");
  const dd = (xs, key) => (xs.find((y) => y.dataset.k === key) || {}).textContent;
  const warn = (xs) => xs.filter((y) => /^warn/.test(y.className)).map((y) => y.className + ": " + y.textContent);
  const day = (t) => new Date(t * 1000).toLocaleDateString([], { day: "numeric", month: "short" });
  const said = "Claude Code can delete this conversation from " + day(at) + " (in 5 days): it was last written " + day(at - 90 * 86400)
    + ", and transcripts are kept 90 days (cleanupPeriodDays in your settings). A message in it starts the 90 days again.";
  const said30 = "Claude Code can delete this conversation from " + day(at) + " (in 5 days): it was last written " + day(at - 30 * 86400)
    + ", and transcripts are kept 30 days (Claude Code's default; cleanupPeriodDays sets it). A message in it starts the 30 days again.";
  let yes = false;
  try {
    ask = async (o) => { asked.push(o); return yes; }; act = async (x) => { sent.push(x); return { ok: true }; };
    await b.on(); yes = true; await b.on();
  } finally { ask = keep.ask; act = keep.act; }
  const got = [pw(gone).disabled, pw(gone).title, box.textContent, b.textContent, pw(soon).disabled, asked.length, asked[0].title, asked[0].ok, asked[0].text,
    JSON.stringify(sent), dd(gone, "Status"), dd(gone, "Can be deleted") === undefined, warn(soon), dd(soon, "Can be deleted"), warn(dflt), warn(later), dd(later, "Can be deleted")];
  const want = [true, "Its conversation is gone: start a new one, or forget it", GONE, "Start a new conversation", false, 2, "Start a new conversation in g-0014?", "Start new",
    "The old conversation cannot be brought back. Its name, folder, rc and resurrect stay; claude starts empty on the same session id (asctl on 0014 --new).",
    '[{"action":"on","new":true,"id":"0014","tmux":"g-0014"}]', "Off · conversation deleted", true, ["warn: " + said], "from " + day(at) + " (at the earliest)",
    ["warn: " + said30], [], "from " + day(now + 20 * 86400) + " (at the earliest)"];
  return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got) + " != " + JSON.stringify(want);
})()`);
// Keep conversations (asctl retention) in Settings: its row drawn from the state with a stand-in
// document (getElementById finds the row), then its chips pressed with ask, act, post and toast stubbed.
run(`var keepDoc = (rows) => {
  const all = (x) => [x, ...(x.kids || []).flatMap(all)];
  const mk = (tag) => ({ tag, textContent: "", className: "", kids: [], dataset: {}, attrs: {}, disabled: false,
    append(...c) { this.kids.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { this.on = f; },
    replaceChildren(...c) { this.kids = c; }, contains(x) { return all(this).includes(x); }, get children() { return this.kids; }, focus() {},
    querySelector(s) {
      const c = /^\\.(\\S+)$/.exec(s), v = /^\\[data-v="(.*)"\\]$/.exec(s);
      return all(this).slice(1).find((y) => c ? y.className.split(" ").includes(c[1]) : v ? y.dataset.v === v[1] : false) || null;
    } });
  return { createElement: mk, getElementById: (id) => (id === "keep" ? rows.row : null), activeElement: null };
};
var keepSeen = (keep) => {
  const d = document, k = S.keep, rows = {};
  document = keepDoc(rows);
  try {
    rows.row = keepRow(); S.keep = keep; keepShow();
    const q = (s) => rows.row.querySelector(s), chips = q(".chips").kids;
    return { v: q(".v").textContent, d: q(".d").textContent, chips: chips.map((c) => c.textContent + (c.kids.length ? "+" + c.kids[0].textContent : "")),
      on: chips.filter((c) => c.attrs["aria-pressed"] === "true").map((c) => c.dataset.v), off: chips.map((c) => c.disabled), row: rows.row };
  } finally { document = d; S.keep = k; }
};`);
check("Keep conversations: the period and where from; its chips (30 default, 90, 180, 1 year, 10 years), yours pressed (30 when not set), one set by hand its own chip in order; not known: said, chips off; off while it runs", `(() => {
  const base = "Claude Code deletes a conversation not used for this long, and its other old files. ";
  const a = keepSeen({ days: 90, where: "your settings", yours: 90, managed: null });
  const b = keepSeen({ days: 365, where: "managed settings", yours: 45, managed: 365 });
  const c = keepSeen({ days: 30, where: "the default", yours: null, managed: null });
  const m = keepSeen({ days: 400, where: "managed settings", yours: null, managed: 400 });
  const n = keepSeen(null);
  pending.add("retention");
  let p; try { p = keepSeen({ days: 90, where: "your settings", yours: 90, managed: null }); } finally { pending.delete("retention"); }
  const got = [a.v, a.d, a.chips, a.on, a.off, b.v, b.d, b.chips, b.on, c.v, c.d, c.on, m.d, m.on, n.v, n.d, n.off, p.off];
  const want = ["90 days", base + "Set in your settings (cleanupPeriodDays).", ["30+default", "90", "180", "1 year", "10 years"], ["90"], [false, false, false, false, false],
    "365 days", base + "Managed settings keep 365 days; yours (45) applies only when longer.", ["30+default", "45", "90", "180", "1 year", "10 years"], ["45"],
    "30 days", base + "Claude Code's default (cleanupPeriodDays not set).", ["30"], base + "Managed settings keep 400 days.", ["30"],
    "Can't tell", "Claude Code's settings (yours or the managed ones) can't be read, or hold a value it refuses: its cleanup is paused until they are fixed by hand.",
    [true, true, true, true, true], [true, true, true, true, true]];
  return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got) + " != " + JSON.stringify(want);
})()`);
check("Keep conversations, a chip: higher: set at once; the pressed one: nothing; lower: what goes asked first (asctl retention --dry-run's words), then set with yes, or nothing; the 30 chip sends default; managed settings longer: no question; higher than yours, a shorter managed one: set at once; one running: nothing; a refused dry run: said, not asked", `(async () => {
  await Promise.allSettled(LATER.slice());
  const keep = { ask, act, post, toast }, asked = [], sent = [], posted = [], toasts = [];
  let yes = false, dry = { ok: true, out: "Claude Code's next cleanup (about once a day) deletes 2 conversations not used in 30 days." };
  const press = async (k, v) => { const r = keepSeen(k); const c = r.row.querySelector('[data-v="' + v + '"]'); const s = S.keep; S.keep = k; try { await c.on(); } finally { S.keep = s; } };
  const mine = { days: 90, where: "your settings", yours: 90, managed: null };
  try {
    ask = async (o) => { asked.push([o.title, o.text, o.ok, o.danger]); return yes; };
    act = async (x) => { sent.push(x); return { ok: true }; };
    post = async (x) => { posted.push(x); return dry; };
    toast = (t) => { toasts.push(t); };
    await press(mine, 180); await press(mine, 90); await press(mine, 30); yes = true; await press(mine, 30);
    await press({ days: 365, where: "managed settings", yours: 90, managed: 365 }, 30);
    await press({ days: 90, where: "your settings", yours: 90, managed: 60 }, 180);
    pending.add("retention"); try { await press(mine, 180); } finally { pending.delete("retention"); }
    dry = { ok: false, error: "no" }; await press(mine, 30);
  } finally { ask = keep.ask; act = keep.act; post = keep.post; toast = keep.toast; }
  const got = [sent, posted, asked, toasts, pending.has("retention")];
  const want = [[{ action: "retention", id: "retention", days: 180 }, { action: "retention", id: "retention", days: "default", yes: true },
                 { action: "retention", id: "retention", days: "default" }, { action: "retention", id: "retention", days: 180 }],
    [{ action: "retention", id: "retention", days: "default", dry_run: true }, { action: "retention", id: "retention", days: "default", dry_run: true },
     { action: "retention", id: "retention", days: "default", dry_run: true }],
    [["Keep conversations 30 days?", "Claude Code's next cleanup (about once a day) deletes 2 conversations not used in 30 days.", "Keep 30 days", true],
     ["Keep conversations 30 days?", "Claude Code's next cleanup (about once a day) deletes 2 conversations not used in 30 days.", "Keep 30 days", true]],
    ["Refused: no"], false];
  return JSON.stringify(got) === JSON.stringify(want) || JSON.stringify(got) + " != " + JSON.stringify(want);
})()`);
Promise.all(later).then(() => process.exit(fail ? 1 : 0));
