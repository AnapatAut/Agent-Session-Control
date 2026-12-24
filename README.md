# Agent-Session-Control

A control panel for Claude Code sessions in tmux. You mark the conversations you care about as
favorites, and turn each one on (a tmux session in its folder, the conversation resumed) and off
from a command line (`asctl`) or a dashboard behind `tailscale serve`. After a reboot only the
favorites that were on and have resurrect on come back, one at a time, once there is memory for
them. What is built and what comes next: [`ROADMAP.md`](ROADMAP.md).

Linux with systemd only (it reads `/proc`, and each user's units run in their systemd user
manager). Needs tmux (3.x; built with systemd, as distribution packages are, for the pane
scopes below), Python 3.9 or newer (standard library only), and Claude Code.

**Contributing:** install the privacy hooks once per clone, `tools/install-hooks.sh` (again
after changing the hooks, `tools/privacy-check.sh` or `tools/privacy-rules`). They refuse a
commit or push that names a machine, a user, a claude.ai session or a credential
([`tools/privacy-rules`](tools/privacy-rules)). They run from copies inside `.git`, so checking
out an older commit does not turn them off. Your own real names (host, users, logins, addresses)
go in `.git/privacy-local`, one per line: it is inside `.git`, so it is never committed.
`tests/lint.sh` runs the same check on every tracked file. A release: raise `asc/VERSION`
(`MAJOR.MINOR.PATCH`), then tag that commit `v` and the same number; the pre-push hook refuses a
tag `vN.N.N` whose commit's `asc/VERSION` says otherwise.

## Install

**For the whole machine**, from a release (its source archive on the repo's Releases page,
unpacked), as root:

```bash
sudo ./install.sh              # install, or upgrade to this release
sudo ./install.sh --uninstall  # remove it (refused while a user still has it set up, or a
                               # process runs its code, such as a claude asctl started)
sudo ./install.sh --force      # replace unit files changed since the last install; with
                               # --uninstall: despite running processes or homes it cannot read
```

The code goes in `/opt/agent-session-control/releases/<id>`. It belongs to root and users can
only read it. `current` points at the release in use, and `/usr/local/bin/asctl` at
`current/bin/asctl`. The units go in `/etc/systemd/user/`, enabled for no one. An upgrade
switches `current` with one rename. A running asctl keeps the release it started from; this
release, the one before it and the last one installed to the end stay, older ones go once no
process runs them. The installer copies the folder once, refusing a link at any level, and reads
nothing from it after that. It refuses, changing nothing, when a path it would write is not its
own (a folder or `/usr/local/bin/asctl` it did not make, a unit file it did not write, a unit
file changed since: keep a change in a drop-in, `<unit>.d/`), when the folder is not a whole
release (one of its six unit files, or `asc/VERSION`, missing), when the code does not compile
or start, or when a release it would use again has changed. It says the version it installed
(`asctl 1.10.0: /usr/local/bin/asctl`) and, when it changed, the one before (`version 1.9.2 ->
1.10.0`; an older one is installed too, said so: a rollback is one command). Every write is
flushed to disk and renamed into place, every delete renames first: an install or uninstall
stopped at any point (a kill, Ctrl-C) is finished by running it again, with no `--force`. Users'
managers read changed units at their next `systemctl --user daemon-reload`. Tests:
`tests/install.sh`.

**Updating**: unpack the source archive of a newer release in a new folder (not over an old one:
every file in its `asc/`, `bin/` and `systemd/` goes into the release), then run `sudo
./install.sh` again from it. The same code is the same release ("installed already": only its
marker is written again). Users keep their favorites, settings and event log, and run nothing
unless the installer says the units changed: then each user who has it set up runs `systemctl
--user daemon-reload`. A running dashboard moves to the new release by itself: once no action
runs, it answers what it took and exits, the next request starts it from the new release (one
sent meanwhile waits), and an open page loads again once no sheet or question is open on it.
A dashboard started from a release before 1.2.0 keeps its code until it next starts (after 10
minutes with no request, so not while a page is in view; or `systemctl --user restart
asctl-dash.service`). Run from a checkout, it never moves. What each release changed, and
what to do beyond installing it: [CHANGELOG.md](CHANGELOG.md).

**Each user** who wants it then runs, as themselves, in a login session of their own (not as
root, not through `sudo -u` or `su`: it needs that user's systemd manager):

```bash
asctl setup                    # shows what it will do and asks; --yes does not ask
asctl setup --remove           # off again: favorites, the event log, the settings and linger stay
```

Setup refuses, changing nothing, while asctl's units are not installed, while an older
tmux-claude-restore install is there (remove it
first with its own `install.sh --uninstall`; this repo has that installer up to commit
`dd28b57`), or while tmux-continuum's restore or boot is on (`set -g @continuum-restore 'off'`
and `set -g @continuum-boot 'off'` in your tmux config: a continuum restore brings every saved
session back at once, past boot's memory gates, and its boot turns its `tmux.service` on again).
It reads `~/.tmux.conf`, the XDG one, the files they `source-file` by a literal path, and the
running server's options. When only the running server still has one on (it read your config
before that said off), setup names the `tmux set -g @continuum-… off` commands that turn it off
there: they touch no session. Then it:

- writes `~/.config/systemd/user/tmux-spawn-.scope.d/asctl.conf` (in the folder your user
  manager reads), so that the kernel's OOM kill of one claude does not end its tmux session
  (`OOMPolicy=continue`);
- disables every other enabled user unit that runs tmux (directly, through `env` or a shell's
  `-c`, or as a template's instance), such as continuum's `tmux.service`; one that runs it
  through a script of its own is not seen. It never stops one: a stop ends every session, so the
  running server stays that unit's until the next boot. `setup --remove` enables it again;
- enables `asctl-tmux.service`, `asctl-boot.service`, `asctl-watch.timer` and
  `asctl-dash.socket`, and starts the timer and the socket;
- on a first setup, turns auto-restart on (`asctl auto-restart off` turns it off);
- last, turns linger on for you (`loginctl enable-linger NAME`, with no sudo: polkit allows it to
  a user for themselves on most systems). Without linger the units start only once you log in,
  so after a reboot nothing comes back until then. Where it is refused (or loginctl does not
  answer), the rest stays done, setup says so with the admin's command (`sudo loginctl
  enable-linger NAME`) and exits 1, and the dashboard shows a notice while linger is off.
  `setup --remove` leaves it on (`loginctl disable-linger NAME` turns it off).

The server gets the user manager's environment, not a login shell's: something your old tmux
unit set in `Environment=` (such as `DISPLAY`) goes in a drop-in,
`~/.config/systemd/user/asctl-tmux.service.d/`.

**The dashboard** needs `~/.config/agent-session-control/dash.json` (it and its folder yours
and writable only by you; read when the dashboard starts, so after a change run
`systemctl --user restart asctl-dash.service`):

```json
{"login": "<your Tailscale login>", "host": "<MagicDNS name>:<port>"}
```

The app is named after the machine, the first part of `"host"`, so dashboards on several
machines tell apart: `box-1 · Agent Session Control` in the tab and the app's window. On a
phone's home screen, which cuts a label to about 11 characters, the machine comes first with
thin spaces round the dot. Under the page's heading: `<account>@<host>`. `"show_user": true`
(optional) adds your account, for two users' dashboards on one machine: `you@box-1 · Agent
Session Control`, on the home screen `box-1 · you`. Your account is then readable without a
login, by any device on the tailnet that reaches the port: the app's manifest and the refusal
page are served before the login check (phone installs need them). A phone shows a new name once
the app is added to it again. A `"name"` (1.7.0 and before) is no longer used: it is ignored,
and the log and the page say so. `"prefix"` (optional) is the path `tailscale serve --set-path`
mounts it on, such as `"/user"`.

and an admin's `tailscale serve` (HTTPS certificates on for the tailnet), one port per user (each
user's dashboard needs an origin of its own; see `asc/dash.py`), on a port `tailscale serve
status` does not list yet: serve replaces an entry already there without asking.

```bash
sudo tailscale serve --bg --https=<port> unix:/run/user/<uid>/asctl/dash.sock   # uid: id -u NAME
```

**Then check**, as that user:

- `asctl setup` again says `asctl is set up already: nothing to do`;
- `loginctl show-user NAME -p Linger` says `Linger=yes` (else nothing comes back after a reboot
  until you log in);
- the dashboard opens at `https://<MagicDNS name>:<port>` with no notice at the top;
- each favorite to bring back after a reboot is on, with `resurrect` in `asctl list`.

**A checkout of your own**, without the machine install: `tools/install-units.sh` writes the
units and the scope drop-in into `~/.config/systemd/user/` (or `$XDG_CONFIG_HOME`'s, or a folder
you name) with that checkout's `bin/asctl` in them. A unit there that is not the same is shown
and left, unless `--force`. Your own units come before the machine's. Then run
`systemctl --user daemon-reload` and `bin/asctl setup` from the checkout.

## asctl

`bin/asctl` keeps a registry of favorite Claude Code sessions and turns each one on (a tmux
session `NAME-ID` in its folder, the conversation resumed) and off (claude gets SIGTERM, then
its tmux session closes). Python 3 standard library only. A conversation is resumed
(`--resume`) only once claude has written its transcript, at its first message; before that it
starts again as new on the same session id (`--session-id`), as `--resume` would find nothing.
Once asctl has seen a favorite's transcript (at a start, at `asctl fav`, or the watcher's next run),
a transcript that is gone means the conversation was deleted (Claude Code's cleanup deletes one not
used for `cleanupPeriodDays`, 30 days by default, or a person did): a start is then refused,
saying so, rather than starting a new empty conversation in its place. `asctl list` shows
"(conversation deleted)"; `asctl on ID --new` starts a new conversation under the same name, and
`asctl forget ID` removes the favorite. Nothing is forgotten on its own. Before that, asctl says
the earliest date Claude Code can delete it (its transcript's last write + the period: the largest
`cleanupPeriodDays` of `~/.claude/settings.json` and the machine's managed settings, else 30; a
project's own settings can only make it longer, and a settings file asctl cannot read, or a value
Claude Code refuses, gives no date): `asctl list` from 7 days before; a message in the
conversation starts the period again. `asctl retention` says the period and where it comes from;
`asctl retention DAYS` (1 to 36500, or `default`) sets it in `~/.claude/settings.json`, the only
Claude Code file asctl writes: that key only, every other one kept, a symlinked file's target
written, through a temp file renamed into place (refused when the file changed meanwhile, or does
not read as a JSON object), the file before kept as `settings.json.asctl-backup`. Lowering the
period that applies says first how many conversations Claude Code's next cleanup deletes (about
once a day), and which favorites, and asks (`--yes`: does not ask; `--dry-run`: only says); the
machine's managed settings, when longer, still apply.
A claude that ends at once is said in seconds, with its exit code (on stderr: the page shows it).

```bash
asctl --version             # asctl 1.10.0 (release <id>): asc/VERSION and the release it runs
                            # from, or (checkout); the dashboard's Settings says the same
asctl live                  # running claudes: pid, session id, tmux session, folder
asctl fav 12345 --name das  # favorite one (by pid, session id or pane %N); its tmux session becomes das-0421
asctl fav <session id>      # a past conversation, in the folder it was started in: the one its
                            # transcript's folder under ~/.claude/projects is named after (not a
                            # subfolder claude's shell went to later); refused when that is not
                            # known or gone: --cwd FOLDER gives one, checked as for `asctl new`
asctl list                  # favorites and their state (starting, stopping or restarting while
                            # asctl's own On, Off, restart or trust runs on one)
asctl new ~/projects/app --name app
                            # a new favorite in that folder (in your home, not hidden; it and the
                            # folders above it to your home yours, writable by no one else), its
                            # tmux session app-0421, started now as a new conversation (--mode,
                            # --rc); a claude
                            # that does not come up leaves nothing (no favorite, no tmux session)
asctl trust 0421            # yes to Claude Code's trust prompt for its folder, where a start left
                            # its claude waiting, only for a folder `asctl new` would take; asctl
                            # never answers that prompt by itself (Off closes a waiting one)
asctl off 0421              # refuses while claude works or another pane runs something; --force
                            # ends it anyway (SIGTERM, then its tmux session closed); a claude
                            # that lives on through both is a failure, said: it runs outside tmux
asctl on 0421               # tmux session das-0421, claude --resume <id> --name das-0421
                            # (refused over the start limit, 80% memory used unless `asctl
                            # start-limit` sets 60 to 85, or if it would leave under 15%
                            # available; --force-memory starts it anyway). --new: a favorite
                            # whose conversation Claude Code deleted starts a new one
asctl mode 0421 manual      # its own permission mode: auto (default), manual, skip. A start follows
                            # the mode the conversation last ran in, whichever it is (its transcript;
                            # a shift+tab change carries over); this one only when none is found
asctl rc 0421 on --title "DB work"   # remote control: a running claude at once when idle,
                            # else from its next start (--next-start: only the setting); a
                            # title other than its name is set at its next start
asctl resurrect 0421 on     # bring it back after a reboot (turns rc on; a resurrect start always has rc)
asctl note 0421 "talks to the API"
asctl cwd 0421 ~/tools/app  # start it in that folder from now on (checked as for `asctl new`;
                            # only while it is off), as when its folder moved
asctl launcher 0421 ~/.local/bin/claude-work
                            # run that in claude's place at every start of it (only while it is
                            # off; - : claude itself again; fav and new take --launcher too)
asctl rename 0421 db        # db-0421; a running claude, when idle, gets /rename db-0421,
                            # which claude also sends to its claude.ai session (the rc title)
asctl rc 0421 renew         # a new claude.ai session with its name (rc off and on, when idle)
asctl restart 0421          # its claude once, in its tmux session (--resume), only when every
                            # claude of it is idle and runs nothing: off and on again; one
                            # outside its tmux session moved into it; a Duplicate: all ended,
                            # one started; one that ended, its tmux session up: again in its pane
asctl forget 0421           # drop the favorite; a running session is left alone
asctl events 0421           # what happened to it (on, off, rename, refused, ended, ...): the
                            # last 50 (--limit N; 200 are kept); no ID: all, machine events too
asctl start-limit 75        # settings: start only under 75% of memory used (60 to 85 in steps of 5;
                            # `default` is 80; no value shows it)
asctl retention 90          # Claude Code keeps a conversation not used for 90 days (its
                            # cleanupPeriodDays, in ~/.claude/settings.json); lowering asks first
asctl auto-restart on       # the watcher starts again a favorite killed under memory pressure (off:
                            # it only logs; see below). The dashboard's gear sets all three too
```

`asctl --help` lists every command and flag.

A launcher (`asctl launcher ID PATH`) is a script of yours that asctl runs in claude's place, with
the arguments claude would get, at every start of that favorite: On, Restart (also one moved in
from outside tmux), the watcher's restart and boot's resurrect. It sets what claude needs around
it (an API key, a proxy, PATH) and ends in `exec claude "$@"`:

```bash
#!/usr/bin/env bash
export HTTPS_PROXY=http://proxy.example.com:3128
exec claude "$@"
```

It must pass every argument on unchanged (asctl reads `--permission-mode` back from claude's
command line), keep Claude Code's folder `~/.claude` (no `CLAUDE_CONFIG_DIR` or other `HOME`:
asctl finds claudes and conversations only there), ask nothing (a prompt holds the start until
asctl gives up), and print no secrets (asctl reads the pane's screen while claude starts, for
Claude Code's prompts). By `exec`, the process is claude itself, which asctl finds as any other.
The file must be in your home, yours, executable, writable by no one else, in folders that are
yours and writable by no one else (hidden ones such as `~/.local/bin` too; a link is followed and
its target checked the same), and not named `claude`. It is checked when set and again at every
start: one that fails refuses the start, saying why (logged; never plain claude instead), and
`asctl list` and the page say so. asctl never reads the script or its environment. `asctl list`
shows `launcher=PATH`; the page shows its file name on the row and its path in the sheet, and
does not set it.

MCP servers are off first for a new favorite: when its first start (`asctl new`, or the Trust
after it) meets Claude Code's prompt for new servers of the folder's `.mcp.json`, one or several,
asctl presses Esc: none used (never Enter, which takes what is selected or ticked; only when
every line of the prompt is as Claude Code draws it and each server is one `.mcp.json` declares;
logged). Claude Code keeps that choice for the project; `/mcp` in claude turns a server on. At any
other start (On, Restart, the watcher's restart, boot), that prompt (as for a server added since)
is not answered, as any other prompt at start: the start leaves its claude waiting there (`asctl
list`: "waiting at a prompt"; the page also says what it asks); answer it in its pane (`tmux
attach -t =NAME`), or Off closes it.

Every action is logged in `~/.local/state/agent-session-control/events.jsonl` (0600; one JSON
line each: time, who (cli, page, watch, boot), what, text). A refused action is logged as
`refused`, one that went wrong after changing something as `failed`. Each favorite keeps its
last 200 events, however old; anything else (machine events, a forgotten favorite's) goes after
7 days, and the file stays under 2 MB. Logging never stops an action.

It never starts a tmux server from its own process (the server would belong to it, and
restarting the dashboard would end every session): with no server running, On starts
`asctl-tmux.service`, which owns it. Every tmux target is exact (`=name`, `=name:`), every
command an argument list (no shell), and a session counts as live only when its PID runs, is a
claude (named `claude`, or Claude Code's version binary run as claude, as background jobs are)
and started when Claude Code's session file says. Tests: `tests/asc.sh`.

`asctl rc` on a running favorite types `/remote-control` (for off, then Disconnect in the dialog it
opens) into that claude's own pane, never with text after it: since Claude Code 2.1.347
`/remote-control <text>` also sends the text to Claude as a message. claude.ai then takes claude's
own name as the title (its name is the favorite's, from `--name` at its start), so nothing more is
typed; a title other than its name (`--title`) is set at its next start (`--remote-control
<title>`), and asctl says so. When Claude Code asks its one-time "Enable Remote Control" question
instead, asctl closes it with Esc, chooses nothing, and says so. When Claude Code is logged out
(claude answers "Run /login"), asctl says that, not "check claude.ai". It types only when claude is idle,
the pane not in copy mode, the prompt empty and nobody typing at its tmux session (no key from an
attached client in the last 5 s, nor while it types), and checks the screen and the session file
before and after. Otherwise it changes only the setting and says why. Claude counts as no longer
idle after two looks at its session file 0.3 s apart. When something changed before Enter, asctl
removes what it typed (only that, and only when nobody else typed), waiting up to 15 s for a busy or
slow claude to take the keys. See `asc/rclive.py`.

A rename does not restart: `--resume` reconnects to the conversation's claude.ai session, which
keeps its title, so only `/rename` changes it. A start with remote control (also a restart,
and Restart in tmux) sends `/rename` with its name once rc is up; when it cannot (claude busy,
rc slow), the name stays owed to claude.ai and the watcher sends it once claude is idle. A
conversation that once ran as a Claude Code
background job takes that job's recorded name back at every start (`nameSource: "peer"`).

asctl says claude.ai took a title only when claude says so: every start has `--debug=bridge
--debug-file` with a file of asctl's own (`rc/ID/debug.log` in its state folder, cleared at each
start; only the lines of claude's remote control), and a `/rename` counts once "Session title
updated successfully" follows the title claude sent. Claude writes nothing when claude.ai does not
take one, so asctl then says the title is not confirmed (also after a start). A conversation moved
from another machine kept the claude.ai session that machine made, and a rename sent there did not
stick. `asctl rc ID renew` (the page: New claude.ai session) turns remote control off and on again
while claude is idle: claude.ai gets a new session, titled with claude's name, and the old link
stops working. With `--debug`, claude shows "Debug mode enabled" at the top of its pane and "Debug"
in its footer.

A restart (`asctl restart`, `rename --restart`) goes ahead only when the
claude is idle and runs nothing: no command (each runs as a child bash that sources claude's
shell snapshot, a background one too) and no subagent (a recent subagent transcript not marked
finished and not ending in a final answer). The same counts as busy for Off.

A favorite's claude can run outside its tmux session: in a terminal window or an IDE's
terminal, in another tmux session, or as a Claude Code background session (`claude --bg`,
`claude agents`; leaving one keeps it running). asctl says where (the program and the terminal,
or the background job) and Off leaves it alone, with one exception: an idle background
session, which Off ends with Claude Code's own `claude stop JOB` (the conversation is kept).
`asctl restart` moves any idle one into its tmux session: it ends it there (`claude stop`, or
SIGTERM as Off sends in a pane), waits until it has ended, and starts it in its tmux session on
the same conversation.

Two or more claudes can hold one conversation (a Duplicate: one resumed in a terminal while
another runs in tmux). `asctl restart` ends every copy, in its tmux session and outside, then
starts one in its tmux session; only when each one is idle (else it names each busy one, its pid
and where it runs, and ends none), each checked again just before it ends. A copy that cannot be
ended stops it there, saying which ended. Both copies write to the one transcript, and `--resume`
takes it up as the copy that wrote last left it.

A claude that ended while its tmux session stayed up (by a signal, or `/exit`) is started again
by `asctl restart` in its pane, as the watcher's restart does: the session one pane, the one its
exit record names, running only the shell its claude left, not scrolled back and not typed in
for 2 minutes, and past the memory gate (`--force-memory` past it). Else it says why: Off closes
that session, then On starts it.

The dashboard offers each as "Restart in tmux", naming the state it showed (`restart --expect
outside|duplicate|ended`: refused if the state changed meanwhile; the page restarts nothing
else); its confirm lists the copies that end. For a claude that ended, the power button closes
its tmux session.

`asctl watch` is one run of the watcher (`asctl-watch.timer`, every 30 s; `asc/watch.py`). It
keeps 5 minutes of memory samples (available memory, and counters that only grow: PSI `full`,
pages swapped, OOM kills), warns once (event log and tmux) under 15% available, and for each
favorite whose claude runs alone in its own tmux session keeps its memory size (what the start
gate expects), follows a new session id (a branch, a rewind) and a new folder (`/cd`), and sends
a rename that claude was too busy to take. When Claude Code's login expires (or reaches its time
limit), claudes drop their remote control one at a time, each writing Claude Code's line "Remote
Control disconnected — … — run /login" in its conversation; others may keep it for hours. A
running claude counts when the last line about its remote control is that one, newer than the
last login (Claude Code's credentials file's modification time: only its time is read), and it
has no remote control now: the watcher logs it once when the first one does and once when a new
login ends it, and the page names them in one note meanwhile. A claude may write megabytes after
that line, so each run reads only what each transcript added since the last (a first read: its
last megabyte). It types nothing for it: one `/login` in any claude brings remote control back
in the others by themselves. A favorite wanted on whose claude ended with its tmux
session still up is logged once, with its exit code and the memory evidence. With
`asctl auto-restart on` (off by default, it only logs; a first `asctl setup` turns it on) it is started again in its own pane when
all hold: ended by a signal (143 SIGTERM, 137 SIGKILL) in this boot under an hour ago, memory
pressure seen around that end, memory steady under the start limit for 2 minutes with room for
its size, not started again in the last 10 minutes (30 once it was started again twice within an
hour: it keeps being killed), its session one pane running only the shell its claude left (the
exit record names it), not scrolled back and not typed in for 2 minutes, one restart per run.
A claude a person ended in its pane (`/exit` or Ctrl-C: exit 0) counts as an Off: the watcher
clears "wanted on" and logs it ("Ended by you" on the page), so a reboot does not bring it back,
and leaves its tmux session as it is. Only an exit record of this boot counts, written after the
favorite's last On (asctl never ends a claude with 0: Off and a restart signal it). Apart from
that, only On, Off and Forget change whether a favorite is wanted on; a claude started again by
hand in its pane is not wanted on until On or Restart in tmux. A favorite's tmux session that
closes, not by asctl (its shell ended, or someone closed it), is logged once. An entry an action
is changing is left to the next run.

`asctl boot` (`asctl-boot.service`, once per boot) starts again the favorites with resurrect on
that were on, the one turned on last first, one at a time: each needs memory under the start
limit steady for 30 seconds (boot samples it every 10 seconds, so the first start comes about 30
seconds after claude.ai answers at the earliest, and each next one at least 30 seconds after the
last) and room for its size; before the first it waits up to 2 minutes for claude.ai, then
starts anyway. A favorite whose tmux session is up already is left to the watcher, and one whose
conversation a live claude holds is left alone. What waits is logged; after an hour the rest are
left for Start. After a tmux server that ended without a reboot: `systemctl --user start
asctl-boot.service`.

`asctl-tmux.service` (`Type=forking`) runs `asctl tmux-server`: a server kept up with no
session (`exit-empty off`), or nothing when one runs already (the old tmux unit's, on the day
of the switch: no second server). A stop or restart of it would end every session, so it
refuses a manual one (`RefuseManualStop`), and a kernel OOM kill in it does not stop it
(`OOMPolicy=continue`). `asctl-wrap` starts claude only once tmux has moved the pane into its
scope, so claude is in that scope too (forked before the move, it stayed in the server's
cgroup). With bash as your shell (tmux's `default-shell`), it starts claude through it as a
terminal would (`bash -i`, so what your `~/.bashrc` sets, such as nvm's node and npx, is on
claude's PATH, also when the dashboard, boot or the watcher started it), back in the favorite's
folder, and by `exec` (the same process); with another shell, claude as is. Tests:
`tests/sandbox.sh` (real systemd in a container: the units, the machine install and setup, a
kernel OOM kill, a reboot).

`asctl dash` serves a dashboard of the same for one Tailscale login, on a unix socket only its
user can open, meant to sit behind `tailscale serve`; it installs as an app (home screen,
launcher). The main page is a list (needs attention, on, off, running claudes not favorited,
past conversations, memory used, by you, other users and the system: memory numbers that may not
be exact, as the card's i says, since other users' shared memory cannot be read and counts as
the system's; its key opens your biggest in RAM, and the swap pill, once 1 MB or more is in
swap, swap by whom the same way and your biggest in swap; a running claude with a made-up name
goes by its chat title, as the Claude apps list it; a session's memory is the PSS of its pane's
processes, shared pages split, so the figures add up); a tap opens a session's sheet with On/Off, remote control
(live; while it is not on, only the setting for its next start, a lime ring when on, as
`asctl rc ID on|off --next-start`), resurrect (also while off; on the list a heartbeat tag, the
same icon as by the sheet's Resurrect, amber while off, as a reboot brings back only favorites
that were on), permissions, rename and forget,
what claude itself last reported, how long
its conversation is (past 100,000 lines Claude Code stops sending it to claude.ai), the date
Claude Code's cleanup can delete it, and its history (its last 200 events, by day, repeats
folded). From 7 days before that date its row has an amber tag ("deleted in 5 d") and its sheet
says why; once deleted, a red tag ("conversation deleted"), On cannot be pressed, and its sheet
offers Start a new conversation (asked first: `asctl on ID --new`) beside Forget. While asctl's own On, Off, restart or
Trust folder runs on a favorite (from any page, the command line, boot or the watcher), its row
says Starting…, Stopping… or Restarting…, never needs attention, and its sheet's controls wait:
the action writes a marker (`mark/ID` in its state folder) once nothing can refuse it, which
counts only while that asctl runs and for 2 minutes at most; Starting and Restarting end once
the new claude is up (a start's claude.ai title is sent while it shows On). A claude that ends
while no such action runs shows as it is ("Ended unexpectedly", "Claude ended", "Ended by you"),
and an exit code shows only when a pane of its session now wrote it (a restart's old pane can
write late). Notices say when asctl boot is bringing
favorites back after a reboot, when asctl is not set up for the user, and when the watcher has
not run for 5 min. The gear by Refresh opens Settings: the start limit (a slider, 60 to 85% used,
the orange mark on the memory bar), the out-of-memory auto-restart switch, Keep conversations
(Claude Code's period, where it comes from, and 30, 90, 180 days, 1 or 10 years to pick; a lower
one asks first, saying what Claude Code's next cleanup deletes), and under them the
version its server runs (`asctl --version`'s, as of the server's start). New session makes a
favorite from its name and a folder pasted by path (`asctl new`), in auto mode, Remote control on
unless turned off there. A past conversation's sheet names the folder it was started in; when
that is not known or no longer exists, it says so with the `asctl fav --cwd` to run, and Favorite
is off. Opened inside another installed app on this machine (such as the serve
dashboard's, with this serve set to open in "This app"), the page shows Back above its title: a
tap goes back to that app. A claude that Claude Code asks whether to
trust its folder waits at that prompt, its card "Waiting for trust": Trust folder, after the
page's own warning, sends asctl only which favorite (asctl trust answers for the folder it has).
One that Claude Code asks something else at start shows "Waiting at a prompt" and what it asks.
When tmux does not answer (a hang, or a client that cannot reach its server), asctl never takes
that for "no server": the page says "tmux did not answer: ...", every card "Unknown" and its
power button off; On, new, boot and asctl tmux-server refuse (none starts a server), and the
watcher does nothing that run, logging it once until tmux answers again. Every request needs
that login and host and must come from another machine (a request from this machine is refused,
as any local user could make one), and every request is refused while another user is the
Tailscale operator (`sudo tailscale set --operator=` clears it); every action needs the page's
token and Origin; the config must be its user's and writable only by them. A refused page shows
only its title and icon; the manifest's `x_title` names it for readers that list serve ports.
See `asc/dash.py`; tests: `tests/dash.sh`.

## Tests

See [`tests/README.md`](tests/README.md). None touches your own tmux, tmux config or systemd
units.
