# Changelog

All notable changes to Agent-Session-Control (`asctl`). Versions are MAJOR.MINOR.PATCH, kept in
`asc/VERSION`; `asctl --version` and the dashboard's Settings say which one runs:

- **patch** (1.0.x): fixes and docs;
- **minor** (1.x.0): new features;
- **major** (x.0.0): an existing install must change something by hand.

Each version's **Upgrading** says what to do beyond installing it. Each version is a git tag
(`vX.Y.Z`) and a GitHub Release with the same notes; install one from its source archive, as the
README's Updating says.

From 1.9.1, each version's **Claude Code** names the Claude Code versions that version was checked
with on real claudes (the test suites drive a fake one), or says it was not, when nothing in it
touches how asctl talks to claude.

## v1.10.0 — 2026-12-24 — Claude Code's login expired: said once, its claudes named

### New
- **When Claude Code's login expires, asctl says so.** When its login expires (or reaches its
  time limit), claudes lose remote control one at a time, each writing "Remote Control
  disconnected — OAuth token unavailable — run /login to restore Remote Control" in its
  conversation, while others keep it for hours. Nothing said so: remote control was just gone.
  The watcher now logs one `logout` event when the first running claude shows it and one `login`
  event when a new login ends it, and the page shows one amber note naming up to three of those
  claudes: "Claude Code's login expired at 09:37: Remote Control dropped in A, B and C. Run /login
  in any one; they all reconnect." One /login in any claude brings remote control back in the
  others by themselves, so asctl types nothing; the note goes as soon as those claudes have remote
  control again or have ended, or the login is new. asctl reads only the modification time of
  Claude Code's credentials file, never the file. Each running claude's conversation is read on
  from where the last read stopped (kept in the watcher's `watch.json`); a first read, such as
  right after this upgrade, takes only its last megabyte.

### Fixed
- **Turning remote control on says when Claude Code is logged out.** When claude answered
  "/remote-control requires a claude.ai subscription. Run /login", `asctl rc ID on` and the page's
  switch said "typed, but its session file does not show the change yet; check claude.ai". They now
  say Claude Code is logged out, and that /login in any claude brings remote control back in all
  of them.

### Claude Code
Checked against real conversations from a login expiry, on Claude Code 2.1.332, 2.1.334, 2.1.336
and 2.1.353: their disconnect lines, the claudes that kept remote control, and running claudes
getting it back by themselves after one /login elsewhere. No claude was driven for this release;
the test suites use a fake one.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself, and the watcher runs it
at its next run.

## v1.9.2 — 2026-12-22 — New session works again on a folder Claude Code has not trusted yet

### Fixed
- **New session on a folder Claude Code has not trusted yet works again.** Since Claude Code
  2.1.351 its prompts' footers are in lower case ("enter to confirm · esc to cancel"), and since
  2.1.353 its trust prompt reads "Trust this folder?" with the folder under it. asctl looked for
  the old wording, so it saw no prompt: a start that met one waited 40 s, said "no claude came up"
  and forgot the session. asctl now reads both wordings, in either case. New session on such a
  folder waits for trust again (Trust folder on the page, or `asctl trust ID`), and a new
  favorite's prompt for its project's MCP servers is answered with Esc again (its one-server
  footer, "Esc to reject", was not matched before either). A spinner's "esc to interrupt"
  (as in "(3s · esc to interrupt)") is not taken for a prompt's footer.
- **The page's On and Off chips match their lists.** A favorite asctl is starting or restarting
  counted as Off on the chips and the filter but was listed under On; it now counts as On, and
  one asctl is turning off as Off.

### Claude Code
Checked with real claudes on Claude Code 2.1.340, 2.1.351, 2.1.352, 2.1.353 and 2.1.354 (their
trust prompts, read from the screen; their MCP prompts too, on all of them but 2.1.353), and end
to end on 2.1.354 and 2.1.355 (New on a folder not trusted, Trust, its MCP prompt answered).

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself.

## v1.9.1 — 2026-12-19 — Remote control turned on in a running claude no longer sends a message

### Fixed
- **Turning remote control on in a running claude no longer sends its title to Claude as a
  message.** Since Claude Code 2.1.347, `/remote-control <text>` turns remote control on and also
  sends the text to Claude as a prompt. asctl typed `/remote-control <title>` for `asctl rc ID
  on`, the page's remote control switch and `asctl rc ID renew`, so with Claude Code 2.1.347 and
  later the title started a turn in that claude and did not become claude.ai's title. asctl now
  types `/remote-control` alone, only once the command menu would take it on Enter (as rc off
  already did), and confirms remote control from claude's session file. claude.ai titles the
  session with claude's own name, the favorite's tmux session name. A favorite with another title
  (`--title`) is told that claude.ai shows claude's name until its next start, which sets the
  title (`asctl restart ID`). When Claude Code asks its one-time "Enable Remote Control" question
  instead, asctl closes it with Esc, chooses nothing, and says to answer it once in that claude.
  Turning it off and starting a claude are unchanged. The page's New claude.ai session question
  names claude's own name.

### Claude Code
Checked with real claudes on Claude Code 2.1.340 (before 2.1.347's change) and 2.1.353.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself.

## v1.9.0 — 2026-12-17 — A deleted conversation said; Keep conversations; a favorite's launcher

### New
- **A conversation Claude Code's cleanup deleted is said, never started anew silently.** Claude
  Code deletes a conversation once its last write is older than `cleanupPeriodDays` (30 days by
  default). A favorite whose conversation it deleted used to start as a new, empty one under the
  same session id, and nothing said so. Now any start of it (On, the page, boot, a restart) is
  refused, saying why; `asctl on ID --new` starts a new conversation under the same name, and
  `asctl list` says "(conversation deleted)". From 7 days before the earliest date it may be
  deleted, `asctl list` says that date and the page shows an amber "deleted in N d" tag; once
  deleted, a red "conversation deleted" tag and Start a new conversation (asked first).
- **`asctl retention`, and Keep conversations in the page's Settings.** It says how long Claude
  Code keeps a conversation not used, and where that comes from (your settings, managed settings,
  the default). `asctl retention DAYS|default` sets it in `~/.claude/settings.json`, the one
  Claude Code file asctl writes: that key only, every other one kept, the file before kept as
  `settings.json.asctl-backup`, refused when the file changed meanwhile or is not a JSON object.
  Lowering it first says how many conversations the next cleanup deletes, and which favorites,
  and asks (`--yes`, `--dry-run`). Managed settings that are longer still apply. The page offers
  30, 90 and 180 days, 1 and 10 years, and asks before a lower one in the same words.
- **A favorite's launcher.** `asctl launcher ID PATH|-` (only while it is off), and `--launcher
  PATH` on `asctl fav` and `asctl new`: a script of yours that asctl runs in claude's place, with
  the arguments claude would get, at every start of that favorite (on, new, restart, one moved in
  from outside tmux, the watcher's restart, boot's resurrect), for example to set environment
  variables for that one favorite. It must end in `exec claude "$@"`, so the claude asctl finds is
  that same process. The file must be in your home, yours, executable and writable by no one
  else, in folders that are yours and writable by no one else, and not named `claude`. It is
  checked when set and again at every start: one that fails refuses the start, saying why and how
  to clear it, and is logged; asctl never starts plain claude instead. asctl looks at the file
  only: it never reads it or its environment. `asctl list` shows `launcher=PATH`; the page shows
  it on the row (red, with a line saying it won't start, when it can't be used) and in the
  sheet, and cannot set one.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself. A conversation already
deleted before this release is said as deleted only if asctl saw it before: asctl remembers a
favorite's conversation from its next start, `fav` or watcher run.

## v1.8.1 — 2026-12-02 — `/rename` no longer left in a busy claude's prompt

### Fixed
- **What asctl types into a claude is no longer left in its prompt when that claude goes busy.**
  A start with remote control sends `/rename` once claude is idle. A claude that had just resumed
  a large conversation could go busy at that moment and take the Backspaces that remove the
  command only after asctl had stopped looking: `/rename <name>` stayed typed in its prompt. Claude
  now counts as no longer idle only after two looks at its session file 0.3 s apart (one read
  while Claude Code writes it is not a change), and asctl waits up to 15 s for its Backspaces to
  empty the prompt. As before, it removes only its own text, and only when nobody else typed.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself.

## v1.8.0 — 2026-12-01 — The app named after the machine; `show_user`

### New
- **The app is named after the machine.** `<machine> · Agent Session Control` in the tab, the
  app's window and what serve-dash lists, the machine being the first part of `dash.json`'s
  `"host"`: dashboards on several machines tell apart. On a phone's home screen, which cuts a
  label to about 11 characters, the machine comes first, with thin spaces round the dot. The
  heading stays "Agent Session Control"; under it, `<account>@<host>` (after login only).
- **`"show_user": true`** in `dash.json` adds your account, for two users' dashboards on one
  machine: `<account>@<machine> · Agent Session Control`, on the home screen `<machine> ·
  <account>`. Your account is then readable without a login by any device on the tailnet that
  reaches the port (the app's manifest and the refusal page are served before the login check).
  Anything but true or false stops the dashboard, saying why.

### Changed
- **`dash.json`'s `"name"` is no longer used.** One that is set is ignored, never refused (even
  one 1.7.0 would refuse); the dashboard's log and a notice on the page say so.

### Fixed
- **The resurrect heartbeat sits level with the tags beside it.** Its class was also an action
  result's, whose top margin put it 5px low; it has a class of its own and is 18px tall, as the
  others.

### Upgrading
Install the release as usual (`sudo ./install.sh` from the unpacked archive). If your `dash.json`
has a `"name"`, remove it (it is ignored); add `"show_user": true` if two users' dashboards on
one machine need telling apart. A phone shows the new name once the app is added to its home
screen again. From 1.6.0 or older, the earlier versions' Upgrading applies too. A dashboard that
runs moves to the new release by itself.

## v1.7.0 — 2026-12-01 — Swap by whom; the resurrect tag a heartbeat; a row's tags on one line

### New
- **Swap by whom, from the swap pill.** The memory card's swap pill opens its own pop-over, as
  its key does for memory: the swap in use split into you, other login users and the system, then
  your biggest in swap (up to 5). Yours is your fair share (SwapPss; VmSwap where that cannot be
  read), other users' their VmSwap (an estimate, as for memory), the system the rest. The pill is
  a button only once it shows 1 MB or more; at 0 MB, or with no swap, it stays plain. It wraps on
  a narrow card instead of running past it. The key's pop-over is now headed "Your biggest in
  RAM".

### Changed
- **The resurrect tag on the list is an icon: a heartbeat.** Grey, or amber while the favorite is
  off; its title says what it is, or why a reboot would not bring it back while off. Not ↻: the
  header's Refresh is that arrow. The sheet's Resurrect setting shows the same heartbeat, so
  opening a favorite says what the tag means.
- **A row's tags get the rest of the row.** On a computer, a note column that nothing ever filled
  held about a third of each row, so a few tags (Working, its memory, rc, resurrect) wrapped onto
  a second line beside empty space. It is gone; a phone's rows are as before.

### Fixed
- **A sheet's "#ID · folder" line no longer runs under its close button (✕)**, on every sheet.

### Upgrading
Install the release as usual (`sudo ./install.sh` from the unpacked archive); nothing else to do.
From 1.5.0 or older, the earlier versions' Upgrading applies too. A dashboard that runs moves to
the new release by itself.

## v1.6.0 — 2026-11-30 — Starting, Stopping and Restarting on the page; rc and Resurrect while off

### New
- **Starting…, Stopping… and Restarting… while asctl's own action runs.** While asctl's On, Off,
  restart or Trust folder runs on a favorite (from the page, the command line, boot or the
  watcher), the page shows Starting…, Stopping… or Restarting… for it, and `asctl list` says
  starting, stopping or restarting: no longer "Ended unexpectedly" or "Claude ended" for a moment,
  and its sheet's controls wait. The action writes a marker (`mark/ID` in its state folder) once
  nothing can refuse it; it counts only while that asctl runs (its pid and process start) and for
  2 minutes at most, so a crashed or hung asctl shows the real state again. Starting and
  Restarting end once the new claude is up (a start's claude.ai title is sent while it shows On).
  A claude that ends while no such action runs shows as before.
- **rc and Resurrect can be changed while a favorite is off.** On its sheet, Resurrect switches
  while it is off. rc, while it is not on (off, at a prompt, its claude ended), changes only the
  setting for its next start (`asctl rc ID on|off --next-start`) and never types into a claude. A
  lime ring on the rc button means on from its next start; solid lime still means live.

### Changed
- **An off favorite with resurrect on: an amber tag, not an extra line.** Its "↻ resurrect" tag is
  amber while it is off, its title saying that a reboot brings back only favorites that were on;
  the line that made its row taller than the others is gone, and its sheet says it in words.
- **A restart's old pane no longer shows as "Ended unexpectedly".** After a restart whose new
  claude did not come up, the old pane's late exit record was shown; an exit record now counts
  only when a pane of the favorite's tmux session now wrote it. A real end in the current pane
  still shows.

### Upgrading
Install the release as usual (`sudo ./install.sh` from the unpacked archive); nothing else to do.
From 1.4.0, 1.5.0's Upgrading applies too. A dashboard that runs moves to the new release by
itself.

## v1.5.0 — 2026-11-28 — `/exit` counts as Off; claude.ai titles confirmed; `asctl rc renew`

### New
- **A claude you end in its pane counts as Off.** `/exit` or Ctrl-C (exit 0) in a favorite's
  pane: the watcher clears "wanted on" and logs it ("Ended by you" on the page), so a reboot does
  not bring it back. Its tmux session is left as it is. Only an exit of this boot, after the
  favorite's last On, counts; asctl itself never ends a claude with 0 (Off and a restart signal
  it). Boot checks the same before it starts one.
- **A tmux session closed not by asctl** (its shell ended, or someone closed it) is logged once.
- **`asctl rc ID renew`** (the page: New claude.ai session, after a confirm): turns remote control
  off and on again while claude is idle. claude.ai gets a new session with the favorite's title;
  the old link stops working. Refused when remote control is not live or no claude runs, and it
  fails plainly if it comes back on the same claude.ai session.
- **`asctl cwd ID FOLDER`**: a favorite's folder from now on, checked as for `asctl new`, only
  while it is off (as when its folder moved).

### Changed
- **A claude.ai title is claimed only when Claude Code confirms it.** Every start gives claude
  `--debug=bridge --debug-file` with a log of asctl's own (`rc/ID/debug.log` in its state folder,
  cleared at each start). After a rename (`asctl rename`, the watcher's owed rename, the name sent
  at a start), asctl says the claude.ai title changed only once "Session title updated
  successfully" follows it within 10 s; otherwise it says the title is not confirmed and names
  `asctl rc ID renew`. With remote control off it says there is no claude.ai title. Before, it
  always claimed it: a conversation moved from another machine kept that machine's claude.ai
  session, and a rename sent there did not stick.
- With `--debug`, claude shows "Debug mode enabled" at the top of its pane and "Debug" in its
  footer.
- **A past conversation's folder is the one it was started in** (the folder Claude Code names its
  transcript folder after), not an old folder after a move or a subfolder claude's shell went to
  later. `asctl fav` of one is refused when that folder is not known or gone, naming
  `asctl fav <id> --cwd FOLDER`; the page's sheet says the same and Favorite is off. Its default
  name comes from the title the page shows.

### Upgrading
Install the release as usual (`sudo ./install.sh` from the unpacked archive); nothing else to do.
A claude that runs now was started without asctl's log: until its next start, a rename says its
claude.ai title is not confirmed. A favorite wanted on whose claude was ended with exit 0 earlier
this boot (tmux session still up) becomes Off at the watcher's next run.

## v1.4.0 — 2026-11-26 — Restart in tmux: a Duplicate, and a claude that ended

### New
- **A Duplicate** (two or more claudes holding one conversation, for example one resumed in a
  terminal while another runs in tmux): Restart in tmux ends every copy once each is idle, then
  starts one in its tmux session on the same conversation. A busy copy refuses it and is named;
  nothing is ended unless all can be.
- **A claude that ended with its tmux session still up** (killed, or `/exit`): Restart in tmux
  starts it again in the same pane. Before, Turn on was refused ("tmux session already exists")
  and the page offered no way out; now its power button closes that session too.
- The page sends the state it showed (`asctl restart --expect`); a state that changed meanwhile is
  refused, not acted on.

### Fixed
- `asctl restart` with a copy running outside its tmux session ended the one in tmux, then failed
  and left the favorite off.

### Upgrading
Install the release as usual (`sudo ./install.sh`); nothing else to do.

## v1.3.0 — 2026-11-26 — `asctl setup` turns linger on

Without linger, a user's units start only once they log in, so after a reboot nothing came back
until then. Until now `asctl setup` only said so.

### Changed
- `asctl setup` now turns linger on itself, as its last step: `loginctl --no-ask-password
  enable-linger <user>`. There is no sudo and no password prompt: polkit allows it to a user for
  themselves on most systems.
- If it is refused (or loginctl does not answer), the rest stays done. Setup says why, gives the
  admin's command (`sudo loginctl enable-linger <user>`) and exits 1.
- `asctl setup --remove` leaves linger on and says so (`loginctl disable-linger <user>` turns it
  off).
- The dashboard shows a notice while linger is off.
- The README has a short list of what to check after setting up.

### Upgrading
Install the release as usual (`sudo ./install.sh` from the unpacked archive), then each user runs
`asctl setup` again to turn linger on. If linger is already on, there is nothing to do.

## v1.2.1 — 2026-11-25 — `asctl setup` with no enabled user service

### Fixed
- `asctl setup` refused on a user with no enabled user service
  ([#1](https://github.com/AnapatAut/Agent-Session-Control/issues/1)): systemd 255 lists none by
  exiting 1 with no message, which setup took for a failure (`asctl: systemctl --user
  list-unit-files: ` and nothing done). Exit 1 with no output and no message now means none; any
  other failure still refuses, with its message.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit); a running dashboard moves to it by itself.

## v1.2.0 — 2026-11-23 — The dashboard moves to a new release by itself

A running dashboard now moves to a new release by itself, and its open page with it: no restart
after an update.

### New
- A dashboard started by `asctl-dash.socket` from a machine install watches where `current`
  points. Once a new release is installed and no action runs, it answers the requests it took and
  exits; the next request starts it from the new release (one sent meanwhile waits on systemd's
  socket). Nothing is cut off mid-action.
- The open page then loads again, once: only while no sheet, question, action or search text is
  open on it, and only once the page answers.
- It stays as it is when `current` points at anything but a whole release, when run without
  systemd's socket, and from a checkout. The installer touches no user's services.

### Changed
- A dashboard's stop (SIGTERM) and idle exit wait for the requests it took too, not only actions.
- `install.sh`'s last line says running dashboards move by themselves.

### Upgrading
Install the release as usual; it says `version 1.1.0 -> 1.2.0`. Users keep their favorites,
settings and event log, and run nothing (this release changes no unit). This one time, a running
v1.1.0 dashboard does not move by itself yet: it takes the new code at its next start (after 10
minutes with no request), or after `systemctl --user restart asctl-dash.service`. From v1.2.0 on,
it moves by itself.

## v1.1.0 — 2026-11-23 — A version

asctl has a version: `asctl --version`, the dashboard's Settings, and the installer say which
release runs. The installer refuses a folder that is not a whole release.

### New
- `asc/VERSION` holds the version (MAJOR.MINOR.PATCH). `asctl --version` says it and what runs:
  `asctl 1.1.0 (release <id>)` from a machine install, `(checkout)` from any other folder.
- The dashboard's Settings shows the version its server runs.
- `install.sh` says the version it installed, and when the release changed, the one before:
  `version 1.0.1 -> 1.1.0`, `version 1.1.0 -> 1.0.2: an older version` (a rollback is installed:
  it stays one command), or `version 1.1.0, as before (other code)`.

### Changed
- `install.sh` refuses, changing nothing, a folder missing any of its six unit files by name (it
  took any 4 before), or with `asc/VERSION` missing or not N.N.N.
- For contributors: the pre-push hook refuses a tag `vN.N.N` on a commit whose `asc/VERSION` is
  not N.N.N. Run `tools/install-hooks.sh` once to get it.

### Upgrading
Install the release as usual; it says `version unknown -> 1.1.0` (releases before this one carry
no version). Users keep their favorites, settings and event log, and run nothing (this release
changes no unit). A running dashboard takes the new code at its next start, or after
`systemctl --user restart asctl-dash.service`.

## v1.0.1 — 2026-11-21 — Docs

Every doc checked against the code. One line of the dashboard changed; nothing else in what asctl
does.

### Changed
- The dashboard's Resurrect line said a favorite comes back after a tmux crash; it comes back
  after a reboot, if it was on (after a tmux crash: `systemctl --user start asctl-boot.service`).
- `asctl --help`: `asctl events` shows the last 50 (`--limit N`; 200 are kept).
- `tools/install-units.sh` now says `asctl setup` comes next (it checks first), not
  `systemctl --user enable`.

### Docs fixed
Install and update from a release only; `install.sh --force` and what stops an uninstall; serving
the dashboard on Tailscale (HTTPS certificates, a free port, the uid); `dash.json`'s `prefix`,
read when the dashboard starts; when the dashboard refuses a request; the watcher's and boot's
conditions; the roadmap's restart gap (10 min, 30 when killed again) and that a first
`asctl setup` turns auto-restart on; the tests' README on the installer suite, timings and what
each script leaves on the host.

### Upgrading
Install the release as usual. Users keep their favorites, settings and event log, and run nothing
(this release changes no unit). A running dashboard takes the new code at its next start, or
after `systemctl --user restart asctl-dash.service`.

## v1.0.0 — 2026-11-21 — First release

A control panel for Claude Code sessions in tmux. You mark the conversations you care about as
favorites, and turn each one on (a tmux session in its folder, the conversation resumed) and off,
from the command line (`asctl`) or a dashboard behind `tailscale serve`.

- `asctl`: list the live sessions, make one a favorite, start a new one in a folder, turn
  favorites on and off, rename, restart, change their mode, Remote Control, notes, and an event
  log.
- After a reboot, only the favorites with resurrect on come back, one at a time, once there is
  memory for them.
- A watcher tells a favorite killed for memory apart from other ends and, if you turn
  auto-restart on, starts it again in place (at most every 10 min, 30 if it is killed again).
- Sessions start only below a memory limit of your own (60 to 85% used).
- The dashboard, installable as an app on a phone: the favorites and their state, new session,
  trust folder, memory by whom, swap, and Settings. When another installed app opens it in its own
  window, Back returns there.
- A machine-wide install (`sudo ./install.sh`), opted into per user with `asctl setup`. The
  installer refuses, changing nothing, when a path it would write is not its own, when the code
  does not compile or start, or when a release it would use again has changed. An install or
  uninstall stopped at any point is finished by running it again, with no `--force`.
