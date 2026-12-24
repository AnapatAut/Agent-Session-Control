# Tests

Seven scripts. None touches your own tmux, tmux config or systemd user units, nor the machine's install.

| Script | Time | Needs | Checks |
|---|---|---|---|
| `tests/lint.sh` | about 1 min | bash, python3, git, jq; `shellcheck` and `node` if installed | bash syntax and shellcheck for every script, `asc/*.py` compiles, `asc/VERSION` is one line `N.N.N`, the three JS files parse, the suites' checks and waits (`tests/checklint.py`, with `tests/bashtree.py`), the strings the sandbox hands to `eval` (`tests/evallint.py`: every `chk` condition and diagnostics, every `wait_for` condition, through `bash -n`), the mutant lists, the case runner, how a mutant run is read (`tests/mutjudge.py`), the mutant runner on toy repos (`tests/mutate-test.sh`), the sandbox's container check with a fake docker (`tests/sandbox-lib-test.sh`); the privacy check of every tracked file |
| `tests/asc.sh` | about 4 min | bash, tmux, jq, python3 | `asctl`: `--version` (a checkout, a release folder), live, fav (a past conversation's folder: the one it was started in, `--cwd`), cwd, on, off (starting, stopping and restarting only while asctl's own action runs; an exit code only from a pane of its session now), rename, restart (a Duplicate, one that ended with its tmux session up, --expect), mode, rc (renew; a claude.ai title claimed only when claude's own log confirms it; Claude Code logged out: its "Run /login" answer), forget, the start limit, the event log, the watcher (an end in its pane taken for an Off, a tmux session closed not by asctl, Claude Code logged out and logged in again, said once each), boot, the tmux server unit and `asctl setup`, with a fake claude on a tmux server of its own and a fake systemctl and loginctl (`tests/asc/bin`) |
| `tests/dash.sh` | about 2 min | bash, tmux, jq, curl, python3; node for the page's logic (skipped without) | the dashboard server: socket and folder modes, the login, Host, Origin and token checks, one request per connection, the API and its actions, past conversations, idle and SIGTERM exit, systemd socket activation; a new release followed (a machine install's release folders, current switched, served from a socket held as systemd holds it, `tests/dash/sockact.py`: it exits once no action runs, answers the requests it took, starts again from the new release; not when current points at anything else, without systemd's socket, or from a checkout); the app's name (the machine first, the home screen's label with thin spaces, `show_user`, an old `name` ignored), the notices (boot, setup, the watcher, an old `name`, Claude Code logged out), the version, the settings (auto-restart, start limit), conversation lengths; the page's styles (a row's columns: its tags in the rest of the row, no empty note column; a sheet's name and folder line clear of its ✕, the heartbeat's size and line (18px as the other tags), no other rule reaching a row's tag's classes, the swap pill a button that wraps); memory and swap by whom (your fair share, other users' estimate, the system the rest; the readers' fallbacks); the page's own logic (`tests/dash/page.js`: row reasons (Starting, Stopping, Restarting, the sheet's controls waiting), rc and Resurrect while not on (only the setting), a row's parts (no note column), the resurrect tag only a heartbeat (the same by the sheet's Resurrect), amber while off (no row line), swap by whom (the swap pill a button from 1 MB in use, its pop-over: by whom, your biggest in swap; an older server: plain), history wording and folding, a past conversation's folder warning, the version line in Settings, the account @ the host under the heading, the page loading again for a new release) |
| `tests/install.sh` | about 1 min | bash, python3, tmux and systemctl on PATH (not run), util-linux `unshare` with user namespaces open to users (on Ubuntu: `kernel.apparmor_restrict_unprivileged_userns = 0`) | the machine install (`install.sh`) as root of a namespace of its own, with a tmpfs over each folder it reads or writes and a passwd of its own (the machine's folders, homes and processes never seen): install, again, upgrades, switching back, units dropped and added, the version it says (newer, older, the same, none before), each refusal (nothing changed; a unit file or `asc/VERSION` missing among them), uninstall and what stops it; a kill at each step of an install, an upgrade and an uninstall, and inside a delete, after which the next run ends as one never killed; each write flushed to disk before its rename |
| `tests/sandbox.sh` | about 8 min | Docker, network for the build only | asctl under real systemd, in a container: `asc.sh` and `dash.sh` on a clean Ubuntu, the dashboard as user units, a real out-of-memory kill, the watcher, Restart in tmux of a claude that ended (in its pane, in its scope), the units from a checkout, the machine install (`install.sh`) and `asctl setup` by a second user, and by a plain third one (linger turned on through polkit, refused with polkit masked or asking for a password), a reboot (the third user's favorite back with nobody logged in), then `setup --remove` and `--uninstall` |
| `tests/privacy.sh` | seconds (`PRIVACY_MUTANTS=1`: about 2½ min) | bash, git | the privacy check and its hooks catch the leaks listed below and let the allowed cases through |
| `tests/mutate.sh` | about 40 min (`MUTANT_JOBS=3`; its baseline about 3 min) | as `asc.sh`, `dash.sh` and `install.sh` | each mutant of `tests/mutants-asc.txt`, `tests/mutants-dash.txt` and `tests/mutants-install.txt`: one safeguard of asctl or its installer broken in a copy must make its named check fail |

```bash
tests/lint.sh
tests/asc.sh                 # prints ok/FAIL per check and a summary; exit 0 = all passed
ASC_ONLY=main tests/asc.sh   # only that case (tests/cases.sh)
ASC_TRACE=1 tests/asc.sh     # after a FAIL, the end of the fake claudes' trace: to find a race
tests/dash.sh
tests/install.sh             # the machine install, in a namespace of its own (no sudo)
tests/mutate.sh              # every mutant; exit 0 only if each is caught by its own check
tests/sandbox.sh             # KEEP=1: leave the container up; --down removes what a run left
```

In `asc.sh`, `dash.sh` and `install.sh` each check prints `  ok    NAME` or `  FAIL  NAME`, the same fixed
name both ways, and after a FAIL what was seen, each line indented further; `  skip  NAME` when
it cannot run here. The lint
refuses a name with a value in it (a pid, an id, a time), used twice in a suite, or on a check in
a loop or a function (it would print more than once), so a name means the same check, once, in
every run. It reads the suites with a small bash parser (`tests/bashtree.py`), and a script it
cannot read fails the lint. A mutant's name holds its file, old text and new text.

A suite is split into cases, functions `case_NAME` that `tests/cases.sh`'s `run_cases` runs
once each, in order; each must pass on its own, after only the suite's setup. `ASC_ONLY=a,b`
runs only those cases (an unknown name exits 2; a mutant run refuses it). After each case the
runner prints `case done NAME` and `== counts NAME <pass> <fail>`: a case that never got there
(a `stop`, an exit at `TEST_STOP_AT`) is unfinished. The lint allows a check in a case function only, and
refuses a call of one other than through `run_cases`.

A wait (`poll`, `poll_gone`, `claude_in`, `start_dash`, and any helper that returns a wait's
failure) must have its status used: it fails a check, or `|| stop` ends the suite with one FAIL,
`setup: NAME`, where what did not come is something the test itself started (a claude in a
session it made, a process of its own). The suites run without `set -e`, so a wait whose status
is dropped goes on, and a "did not happen" check after it passes without testing anything; the
lint refuses one, and a poll loop written out by hand. On exit `asc.sh` and `dash.sh` end what
they started (`tests/reap.sh`: their jobs and their children, then what the test tmux server's
panes run) before removing their folder; `install.sh`'s namespace ends everything in it.

The dashboard's token never goes on a command line, where any user on the machine can read it
with `ps`: `dash.sh` sends it as `-H @<(printf 'X-Asctl-Token: %s\n' "$TOK")` (printf is a
builtin), and the lint refuses `$TOK` (or an `X-Asctl-Token` header with a `$`) in any word of
any command, assignments and `$( )` text too, but in `printf` (not `-v`), `echo`, `[` and `test`.

A mutant is a line `file %%% old %%% new %%% check %%% case` of `tests/mutants-asc.txt`,
`tests/mutants-dash.txt` or `tests/mutants-install.txt`: a change to asctl (or, in the last,
to `install.sh` only), and the check, in its case, that must fail with it.
Its old text must be found exactly once in its file (a `⏎` in old or new stands for a newline, so
it can take in the line after or before it); the lint (`tests/mutantlint.py`) refuses one that is
not, a line given twice, a change that no longer parses (a mutant that breaks the syntax fails
every check, a catch that tests nothing), and a check or case that is not the suite's. A mutant
must never take a suite off its fakes onto the real machine: a change to a line marked
`# isolation:` (where asctl picks the test's tmux socket, `systemctl`, `loginctl` or `claude`) is
refused, as is a new text naming `systemctl`, `loginctl`, `claude`, `env -i`, or an `env=` not built
from `os.environ`,
more often than the old one. A mutant whose module then fails at import (imported apart, in a
bare environment) is BROKEN.
`tests/mutate.sh` copies the tracked files to `/tmp/asc-mut.<run id>` and first runs every case
alone as the baseline: all `ok`, no `skip`, each case done, exactly the source's checks (else
exit 2, no verdicts). Then each mutant, `MUTANT_JOBS` (default 3) at a time, started longest
case first (by the baseline's times, so no long one runs alone at the end; reported in the
lists' order), in a copy of its own: its case alone, stopped at its check (`TEST_STOP_AT`); that check failing twice is CAUGHT.
Else the whole suite (`(full)`): failing twice, CAUGHT; the check `ok`, every case done and the
baseline's checks, SURVIVED; anything else (a FAIL elsewhere only, flaky, its case failing it
once, its case run cut short before its check) UNCLEAR. A run over its time limit, or with
pressure from a second before it to
a second after (available memory under 15%, tasks stalled on memory 0.1 s or more (PSI "full"),
a kernel OOM kill, a line in earlyoom's kill file if it can be read, the sampler stalled, the
clock set back, PSI or the OOM count no longer readable, `/tmp` with under 1024 MiB or 10000
inodes free: a write failing there would look like a check failing), never gives a verdict:
UNCLEAR; and once there is pressure no more mutants start (the rest UNCLEAR). It is refused at
the start when `/tmp` is that short of space. Each mutant's verdict is followed
by its runs' times (`runs: 8.1 s, 8.3 s`; its case's runs, then the whole suite's), to see
where the time goes. `MUTANTS_FULL=1` runs every mutant on its whole suite (slow; for
comparing). The suites' own folders and
tmux sockets (`TMPDIR`, `TMUX_TMPDIR`) are in its folder. It holds a lock in
`/run/user/<uid>` (one mutant run at a time), is refused while a process of an earlier run still runs (one killed with no cleanup), and
on any exit ends every process it started and removes its folder. Do not edit a test script while it runs: bash reads a script
as it goes, and the run breaks.

## The sandbox

`tests/sandbox.sh` builds `tests/sandbox-asc/Dockerfile` (Ubuntu 24.04 booting real systemd
and polkit, two lingering users and a plain third, the repo's tracked files in `/opt/asc`) with a throwaway buildx builder,
and runs one container with no network but loopback, no mounts, no published ports, not
privileged, no new privileges, fewer capabilities, 1 GiB of memory and no swap, a process
limit and the highest OOM score. The options, and the whole `HostConfig` docker must give a
container made with them, are written out in `tests/sandbox-lib.sh`: the container is
created, compared field by field before it starts (any difference, a field more or less,
aborts the run; `tests/sandbox-lib-test.sh`, run by the lint, shows each dangerous change
reported), then checked from inside after the start. The Dockerfile's `base` stage has no repo
files, for a later runner that copies its own into each container. Root inside is still root on the
host with fewer capabilities (systemd needs
`SYS_ADMIN`), so the box is for this repo's own code only; the tests run as the two users,
except `install.sh`, which runs as root by design. Its sections:

1. systemd and the users' managers;
2. `asc.sh` and `dash.sh` on a clean Ubuntu, as a user with its user manager's bus (so tmux
   makes pane scopes) and node: a suite that skips anything fails here;
3. the dashboard as user units (socket activation, modes, idle exit, a stop that waits);
4. a real out-of-memory kill kept inside a capped unit;
5. the watcher: a favorite's claude killed by the kernel, told apart from other ends, and
   started again in place;
6. the units from a checkout (`tools/install-units.sh`): the tmux server unit, On with no
   server, the pane scopes;
7. the machine install: refusals (not root, a path not its own, its folder another user's, a
   changed unit, a link in the checkout), the release and its modes, upgrades and pruning, a
   real SIGKILL before its first unit rename finished by a plain run (a user's manager then
   loads the new unit); then `asctl setup` by a second
   user whose old `tmux.service` (as tmux-continuum writes it) runs: refused while continuum's
   boot is on, then that unit disabled but its server left up; its dashboard (the machine's
   units) exits by itself for a new release and starts again from it;
8. a reboot (`docker restart`): each user's favorite with resurrect on comes back by
   `asctl-boot.service`, the second user's from the installed release, and the old unit stays
   off;
9. `install.sh --uninstall` refused while a user has it set up; that user's `asctl setup
   --remove` (the old unit enabled again); `--uninstall` refused while a process runs its code,
   then `--uninstall --force` removes it (that user's session left running).

## What `privacy.sh` covers

In throwaway git repos (no network, no global git config): these kinds of leak (a home folder outside the test users, a macOS home, a claude.ai session link or
id, a real UUID, an email, a MagicDNS name, a tailnet address (IPv4, and IPv6 in any case or form), a GitHub token, a private key)
and a name from the local file in another case are caught by `--tree` (the rules for other
tokens, such as Tailscale and Anthropic keys, are not tested one by one); the allowed cases pass
(a test user's home, `/home/$u`, GitHub and Anthropic noreply emails, `git@github.com`, the
one-digit test UUID, an address outside the tailnet range (IPv4, and IPv6 next to its /48 or a documentation one), a local name inside a longer
word); a file name is checked; the rules file and checker pass their own check. `--staged`
catches a leak, a binary file and an author email; `--msg` catches a session trailer and
checks git's comment lines too (only the diff below a scissors line is left out). The hooks: a commit with a leak or a trailer is refused, a
clean one passes; a push of a leak committed past the hooks and then removed is refused and
the remote does not move; a new branch is checked only for the commits the remote lacks; a
pushed message trailer and author email are refused; a force push over a remote commit this
clone never had works; an annotated tag's message is refused; a release tag `vN.N.N` (plain or
annotated) is refused unless its commit's `asc/VERSION` says `N.N.N`, and another tag name is
not held to it. Cases found in review: an added
line starting with `++ `, a leak added while resolving a merge, a pure rename, an empty file's
name, a tab in a file name, a local name joined by `_`, an encoded `~/.claude/projects/` folder,
a dangling symlink, a linked worktree, a broken rule (it must stop the check with exit 2), a
tag inside a tag, a tag on a blob or a tree, a commit hidden by `git replace`, a merged tag's
`mergetag` header, text after a bare scissors line; and no false alarm on `--home-dir` or a
file of blank lines; a local name in a branch or tag name, a root commit with `log.showRoot=false`,
a message after a `\002` byte; the installed hooks still run on a branch without `.githooks`,
hooks used straight from `.githooks` refuse; a moved clone keeps its hooks; a `gpgsig` line in a
message body and a leak behind a stale tracking ref are refused; the installer keeps someone
else's hook and refuses while `core.hooksPath` points elsewhere; a remote with 60000 refs still
works; a git that fails part way (a missing object) stops the check with exit 2; a local file of only comments refuses nothing; a hand-made
`gpgsig-x` header is checked. `PRIVACY_MUTANTS=1 tests/privacy.sh` (about two and a half
minutes) also breaks the checker, its rules, the hooks and their installer 43 ways,
one at a time in a copy; each must make the test fail.

## What they change on the host

`asc.sh` and `dash.sh`: a temp folder (their HOME) and tmux servers of their own
(`tmux -L asc-test-<pid>` or `asc-dash-<pid>`, and short-lived `asc-*-<pid>` ones), all removed
at the end. `install.sh`: nothing outside its own namespace. `privacy.sh`: a temp folder.
`mutate.sh`: its folder `/tmp/asc-mut.<run id>`, removed at the end, and an empty lock file,
`/run/user/<uid>/asc-mut.lock`, kept. `sandbox.sh`: the image `asc-sandbox`, the container `asc-sandbox` and the network
`asc-sandbox-net` (kept only as the run's lock), removed at the end unless `KEEP=1`; the builder
`asc-sandbox-builder`, removed after the build, and the BuildKit image if the run pulled it;
only those exact names are ever removed.

## Limits

- `claude` is a fake (`tests/asc/bin/claude`). Its trust prompt and screens follow Claude Code
  as checked on the real one; if a later Claude Code changes them, check against the real one
  on a separate `tmux -L` server.
- The sandbox is Ubuntu 24.04, tmux 3.4 and systemd 255 only.
- `dash.sh` uses a fake `ip` (`tests/dash/bin/ip`: loopback and 192.0.2.77, the same on every
  machine), so the dashboard's reading of a real `ip -j addr` is not tested.
- `tests/install.sh` runs `install.sh` as root of a user namespace, not as real root: a folder
  that is not root's, and running it as a user, are tested in the sandbox only (section 7),
  with real systemd. A kill comes between two of its commands (`mv`, `rm`, `ln`, `mktemp`,
  `sync`), or inside a folder's delete; not inside its Python copy, compile or import, which
  write only the staging folder. A power cut is not tested: that each write is flushed before
  its rename is. It does not run in the sandbox: Docker masks parts of the container's /proc,
  so the kernel refuses the fresh /proc of its pid namespace (`unshare: mount /proc failed`);
  the sandbox has its own real-root install checks (section 7).
