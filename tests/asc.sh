#!/usr/bin/env bash
# Tests of asctl (registry, live, fav, on, off, rename, restart, mode, rc, forget, the event log,
# the watcher, boot, the tmux server unit, setup) with the fake claude in tests/asc/bin, a
# throwaway HOME and a tmux server of their own (tmux -L). Touches neither your tmux nor your
# ~/.claude. About 4 min, no network.
#   tests/asc.sh                  prints ok/FAIL per check; exit 0 = all passed
#   ASC_ONLY=<case,...> tests/asc.sh   only those cases (tests/cases.sh)
#   ASC_TRACE=1 tests/asc.sh      after a FAIL, the end of the fake claudes' trace (each key, frame,
#                                 status change and tmux send-keys, timed): to find a race
# Its mutants (changes to asctl each check must catch) are in tests/mutants-asc.txt, run by
# tests/mutate.sh. TEST_STOP_AT=<check>: exit right after that check's FAIL (the mutant run).
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d) || exit 2
export ASC_TMUX_SOCKET="asc-test-$$" ASC_CLAUDE="$REPO/tests/asc/bin/claude"
export HOME="$T/home" XDG_STATE_HOME="" XDG_CONFIG_HOME="" SHELL=/bin/bash
unset TMUX
mkdir -p "$HOME" "$T/fakebash"
cp "$(command -v bash)" "$T/fakebash/claude"
if [ -n "${ASC_TRACE-}" ]; then  # each tmux send-keys (asctl's and the suite's) in the fake claudes' trace
	mkdir "$T/tracebin"
	printf '%s\n' '#!/usr/bin/env bash' 't0=${EPOCHREALTIME/./}' "$(printf '%q' "$(command -v tmux)")"' "$@"; r=$?' \
		'case " $* " in *" send-keys "*) printf "%s tmux %s -> %s in %s ms\n" $((t0 / 1000)) "$*" $r $(((${EPOCHREALTIME/./} - t0) / 1000)) >> "$HOME/fake-trace.log" ;; esac' \
		'exit $r' > "$T/tracebin/tmux"
	chmod +x "$T/tracebin/tmux"; export PATH="$T/tracebin:$PATH"
fi
export FAKE_BASH="$T/fakebash/claude"
# Memory as asctl sees it (asc/memory.py): plenty, unless a test says otherwise.
mem() { printf 'MemTotal: %s kB\nMemAvailable: %s kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' "$1" "$2" > "$T/meminfo"; }
export ASC_MEMINFO="$T/meminfo"
mem 32000000 16000000
# Memory pressure counters as the watcher reads them (asc/memory.py): PSI full total (µs), pages
# swapped in and out, OOM kills.
vm() { printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=%s\n' "$1" > "$T/pressure"
	printf 'nr_free_pages 1\npswpin %s\npswpout %s\noom_kill %s\n' "$2" "$3" "$4" > "$T/vmstat"; }
export ASC_PRESSURE="$T/pressure" ASC_VMSTAT="$T/vmstat"
# On starts asctl-tmux.service when no tmux server runs: a fake systemctl (never the real one).
export ASC_SYSTEMCTL="$REPO/tests/asc/bin/systemctl"
# Setup turns linger on with a fake loginctl (never the real one), in a linger folder of the run's.
export ASC_LOGINCTL="$REPO/tests/asc/bin/loginctl" ASC_LINGER_DIR="$T/linger"
export ASC_CLAUDE_MANAGED="$T/managed"  # Claude Code's managed settings: a folder of the run's, not the machine's
vm 0 0 0 0
tm() { tmux -L "$ASC_TMUX_SOCKET" -f /dev/null "$@"; }
. "$REPO/tests/reap.sh"
# What the run started ends before its folder goes (else a job still running, such as a boot when
# a check failed first, writes into it again after the rm): its jobs and their children, then the
# test tmux server and what its panes run. Each call to that server has a time limit: kill-server
# once hung for hours on a stuck test server (and with it this run).
cleanup() {
	local srv panes=
	reap $$
	srv=$(timeout -k 1 5 tmux -L "$ASC_TMUX_SOCKET" -f /dev/null display -p '#{pid}' 2>/dev/null) && tree_of "$srv" && panes=${kids[*]}
	timeout -k 2 10 tmux -L "$ASC_TMUX_SOCKET" -f /dev/null kill-server 2>/dev/null
	# shellcheck disable=SC2086  # pids
	end_pids $panes
	timeout -k 2 10 tmux -L "asc-empty-$$" -f /dev/null kill-server 2>/dev/null  # case tmux_silent's, if it stopped
	rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/"{"$ASC_TMUX_SOCKET","asc-empty-$$","asc-silent-$$","asc-stale-$$"}; rm -rf "$T"
}
trap cleanup EXIT
pass=0 fail=0
# One check, one fixed name: `ok NAME` or `bad NAME [DETAILS]`, the same NAME both ways, never a
# value in it, and run once: not in a loop or a function (tests/checklint.py, run by
# tests/lint.sh). DETAILS, what was seen, go on the lines after the FAIL, each indented.
# `skip NAME WHY` for a check that cannot run here.
ok()   { echo "  ok    $1"; pass=$((pass + 1)); }
bad()  { echo "  FAIL  $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; trace_end; fail=$((fail + 1)); [ "${TEST_STOP_AT-}" != "$1" ] || exit 1; }
# ASC_TRACE set: the end of the fake claudes' trace (tests/asc/bin/claude), after a FAIL or stop
trace_end() { [ -z "${ASC_TRACE-}" ] || [ ! -f "$HOME/fake-trace.log" ] || { echo "        trace, now $(date +%s%3N):"; tail -30 "$HOME/fake-trace.log" | sed 's/^/          /'; }; }
skip() { echo "  skip  $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; }
# A setup step that did not come (what the test itself started: a claude in a session it made, a
# process of its own): one FAIL, "setup: NAME" (NAME fixed, as a check's), and the suite ends there,
# as each check after it would test nothing. Its exit must end the suite: never inside ( ), $( ),
# <( ), a pipeline or an & job.
stop() { echo "  FAIL  setup: $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; trace_end; fail=$((fail + 1)); echo "asc: $pass passed, $fail failed (stopped at a setup step)"; exit 1; }
# Waits: CMD... (run in this shell, so a function may set variables) every 0.1 s until it succeeds
# (poll) or fails (poll_gone), at most LIMIT whole seconds of pauses, then once more; non-zero at
# the limit. Each wait's status must be used: a check, `|| stop`, or `|| return 1` in a helper
# (tests/checklint.py).
poll()      { local _poll_i; for ((_poll_i = 0; _poll_i < $1 * 10; _poll_i++)); do "${@:2}" && return 0; sleep 0.1; done; "${@:2}"; }
poll_gone() { local _poll_i; for ((_poll_i = 0; _poll_i < $1 * 10; _poll_i++)); do "${@:2}" || return 0; sleep 0.1; done; ! "${@:2}"; }
asctl() { "$REPO/bin/asctl" "$@"; }
# What asctl writes to stderr (its exit status is checked separately, if at all).
errof() { { "$REPO/bin/asctl" "$@" >/dev/null; } 2>&1; true; }
REG="$HOME/.local/state/agent-session-control/registry.json"
jqe() { jq -r "$1" "$REG"; }
# The arguments of the last claude started (a /rename typed after a start comes later in the log).
lastargs() { grep ' args=' "$HOME/claude-args.log" | tail -1; }
# grep that reads all its input: grep -q stops at the first match, and the writer's broken
# pipe would then fail the pipeline (pipefail), taking the wrong branch of a check.
seen() { grep "$@" >/dev/null; }
# flagged: after a fake claude flag file changed (fake-busy, fake-wait, ...), until each running
# fake claude has written its session file since (it reads the flags as it writes it), at most 5 s:
# never a fixed sleep, which a busy host outlasts
flagged() { : > "$T/flag-mark"; poll 5 flag_seen || stop "each fake claude wrote the flag change"; }
flag_seen() {
	local f p
	for f in "$HOME"/.claude/sessions/*.json; do
		p=${f##*/}; p=${p%.json}
		[[ $p =~ ^[0-9]+$ ]] && [ "$(cat "/proc/$p/comm" 2>/dev/null)" = claude ] && seen statusUpdatedAt "$f" || continue
		[[ $(awk '{sub(/.*\) /, ""); print $1}' "/proc/$p/stat" 2>/dev/null) == [RSD] ]] || continue  # stopped: never writes
		[ -n "$(find "$f" -newer "$T/flag-mark" 2>/dev/null)" ] || return 1
	done
}
. "$REPO/tests/cases.sh"
# The pid of the live fake claude in a tmux session, now (one look, no wait).
claude_now() {
	local pp c
	for pp in $(tm list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null); do
		c=$pp
		[ "$(cat /proc/"$pp"/comm 2>/dev/null)" = claude ] || c=$(pgrep -P "$pp" -x claude | head -1)
		[ -n "$c" ] && [ -f "$HOME/.claude/sessions/$c.json" ] && { echo "$c"; return 0; }
	done
	return 1
}
# The same, waiting up to 10 s. A check that no claude was started looks once, with claude_now,
# right after the asctl command returned: every start waits for its claude's session file before
# it returns (asc/cli.py wait_started; checked by "on returns only once its claude is up").
claude_in() {
	local i
	for i in $(seq 1 50); do
		claude_now "$1" && return 0
		sleep 0.2
	done
	return 1
}
# A case's setup: the tmux server up, kept with no session.
server_up() { tm start-server \; set -g exit-empty off || stop "the tmux server for the case"; }
# A live fake claude started by hand in a tmux session, as a user would (folder trusted).
W="$T/work"; mkdir -p "$W"
printf '%s\n' "$W" > "$HOME/fake-trusted"
SID=11111111-2222-4333-8444-555555555555

# Helpers more than one case uses.
# A new fake transcript of session $1 started in folder $2, kept where Claude Code keeps it: under
# the folder's name as Claude Code writes it (asc/past.py project_name; these paths are ASCII), any
# older copy gone. Prints its path. tfile: the path of session $1's transcript (not the fake
# claude's own copy in -fake, where it records what a typed command printed).
tnew() { local d; rm -f "$HOME"/.claude/projects/*/"$1.jsonl"; d="$HOME/.claude/projects/$(printf '%s' "$2" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$d" && printf '%s/%s.jsonl\n' "$d" "$1"; }
tfile() { compgen -G "$HOME/.claude/projects/*/$1.jsonl" | grep -v '/-fake/' | head -1; }
start_of() { awk '{ sub(/.*\) /, ""); print $20 }' "/proc/$1/stat"; }
sfile() { printf '{"pid":%s,"sessionId":"%s","cwd":"/","procStart":"%s"%s}\n' "$1" "$2" "$3" "${4:-}" > "$HOME/.claude/sessions/$1.json"; }
live_has() { asctl live | seen "$1"; }
SD="$HOME/.local/state/agent-session-control"
watch() { ASC_BY=watch asctl watch; }
evn() { jq -s --arg k "$1" '[.[] | select(.kind == $k)] | length' "$SD/events.jsonl"; }
last() { jq -s -c --arg k "$1" '[.[] | select(.kind == $k)] | last' "$SD/events.jsonl"; }
# Seed 6 min of samples (as if the watcher had run every 30 s), from the fake readings now.
# (Runs of the tests come seconds apart, so samples taken since stay inside the 5 min kept.)
seed() { python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import memory, registry
s = memory.sample(); now = int(time.time())
registry.write_private(registry.state_dir() + "/memory.json", [dict(s, t=now - 30 * i) for i in range(12, 0, -1)])' "$REPO"; }

case_no_tmux_server() {
echo "== no tmux server"
asctl list >/dev/null && ok "list works with nothing set up" || bad "list works with nothing set up" "list fails with nothing set up"
asctl live | seen 'no live claude' && ok "live: none" || bad "live: none" "live: wrong when none"
}

case_version() {
echo "== asctl --version"
V=$(cat "$REPO/asc/VERSION")
[ "$(asctl --version 2>&1)" = "asctl $V (checkout)" ] && ok "--version from a checkout: the version, (checkout)" || bad "--version from a checkout: the version, (checkout)" "$(asctl --version 2>&1)"
# As a machine install has it: releases/<12 hex>/, reached through a link (bin/asctl follows it).
mkdir -p "$T/opt/releases/0123456789ab" "$T/other/0123456789ab"
cp -R "$REPO/asc" "$REPO/bin" "$T/opt/releases/0123456789ab/"; cp -R "$REPO/asc" "$REPO/bin" "$T/other/0123456789ab/"
ln -s releases/0123456789ab "$T/opt/current"
[ "$("$T/opt/current/bin/asctl" --version 2>&1)" = "asctl $V (release 0123456789ab)" ] && ok "--version from a release folder: the version and its release" || bad "--version from a release folder: the version and its release" "$("$T/opt/current/bin/asctl" --version 2>&1)"
[ "$("$T/other/0123456789ab/bin/asctl" --version 2>&1)" = "asctl $V (checkout)" ] && ok "--version: a folder named like a release outside releases/ is a checkout" || bad "--version: a folder named like a release outside releases/ is a checkout" "$("$T/other/0123456789ab/bin/asctl" --version 2>&1)"
printf '1.1.0<b>\n' > "$T/opt/releases/0123456789ab/asc/VERSION"
[ "$("$T/opt/current/bin/asctl" --version 2>&1)" = "asctl unknown (release 0123456789ab)" ] && ok "--version: a VERSION not N.N.N said as unknown" || bad "--version: a VERSION not N.N.N said as unknown" "$("$T/opt/current/bin/asctl" --version 2>&1)"
}

# shellcheck disable=SC2329  # helpers run only through poll
case_main() {
echo "== fav"
# The server stays up with no session, as asctl-tmux.service will keep it (exit-empty off).
server_up
tm new-session -d -s dev -c "$W" -- "$ASC_CLAUDE" --session-id "$SID" --name dev
pid=$(claude_in dev) && ok "a hand-started claude is up" || bad "a hand-started claude is up" "the hand-started claude did not come up"
asctl live | seen "$SID.*dev" && ok "live: lists it with its tmux session" || bad "live: lists it with its tmux session" "live: does not list it"
errof fav "$pid" --cwd "$W" | seen -F -- '--cwd is for a past conversation' && ok "fav --cwd of a running claude refused (its folder is its own)" || bad "fav --cwd of a running claude refused (its folder is its own)" "fav --cwd of a live claude accepted"
asctl fav "$pid" --name das >/dev/null && ok "fav by pid" || bad "fav by pid" "fav by pid failed"
id=$(jqe '.entries | keys[0]')
[[ $id =~ ^[0-9]{4}$ ]] && ok "the id is 4 digits" || bad "the id is 4 digits" "bad id: $id"
tm has-session -t "=das-$id" 2>/dev/null && ok "its tmux session renamed to das-<id>" || bad "its tmux session renamed to das-<id>" "tmux session not renamed"
[ "$(jqe ".entries[\"$id\"].session_id")" = "$SID" ] && ok "the entry holds its session id" || bad "the entry holds its session id" "the entry's session id is wrong"
[ "$(stat -c %a "$REG")" = 600 ] && ok "registry mode 0600" || bad "registry mode 0600" "registry mode $(stat -c %a "$REG")"
asctl fav "$SID" >/dev/null 2>&1 && bad "fav of the same session twice refused" "fav twice accepted" || ok "fav of the same session twice refused"
asctl list | seen "^$id  das-$id .*on " && ok "list: on" || bad "list: on" "list: not on: $(asctl list)"

echo "== off"
asctl off "$id" >/dev/null && ok "off" || bad "off" "off failed"
tm has-session -t "=das-$id" 2>/dev/null && bad "its tmux session closed" "tmux session still there after off" || ok "its tmux session closed"
runs() { local st; st=$(ps -o stat= -p "$1" 2>/dev/null) && [[ $st != Z* ]]; }  # a zombie has ended
runs "$pid" && bad "claude ended" "claude still runs after off" || ok "claude ended"
[ "$(jqe ".entries[\"$id\"].want_on")" = false ] && ok "want_on false after off" || bad "want_on false after off" "want_on not false after off"
asctl list | seen "^$id .* off " && ok "list: off" || bad "list: off" "list: not off"

echo "== on"
# claude up 1.5 s late: an on that does not wait returns before it, every time
touch "$HOME/fake-slow-start"
asctl on "$id" >/dev/null && ok "on" || bad "on" "on failed"
claude_now "das-$id" >/dev/null && ok "on returns only once its claude is up" || bad "on returns only once its claude is up" "no claude in das-$id as on returned"
rm -f "$HOME/fake-slow-start"
pid=$(claude_in "das-$id") && ok "claude up in das-<id>" || bad "claude up in das-<id>" "no claude in das-$id"
# tmux with systemd moves each pane into a scope of its own just after starting it; claude must
# be forked after that, in the wrapper's scope, not left in the server's cgroup.
cg() { cut -d: -f3 "/proc/$1/cgroup" 2>/dev/null; }
wp=$(ps -o ppid= -p "$pid" | tr -d ' '); sp=$(tm display -p '#{pid}')
if [ "$(cg "$wp")" = "$(cg "$sp")" ]; then skip "claude is in its pane's scope, not the server's cgroup" "no pane scopes here (no user bus for tmux)"
else [ "$(cg "$pid")" = "$(cg "$wp")" ] && ok "claude is in its pane's scope, not the server's cgroup" || bad "claude is in its pane's scope, not the server's cgroup" "claude in $(cg "$pid"), its pane in $(cg "$wp")"; fi
# dev's claude had no message yet, so no transcript: started as new on its session id (--resume
# would find nothing, and claude would exit at once)
lastargs | seen -- "--session-id $SID --name das-$id --permission-mode auto" && ok "no transcript yet: started with --session-id, --name and the mode" || bad "no transcript yet: started with --session-id, --name and the mode" "wrong args: $(lastargs)"
[ "$(jqe ".entries[\"$id\"].want_on")" = true ] && ok "want_on true after on" || bad "want_on true after on" "want_on not true after on"
asctl on "$id" >/dev/null 2>&1 && bad "a second on refused (session exists)" "a second on accepted" || ok "a second on refused (session exists)"
tm rename-session -t "=das-$id" moved
asctl on "$id" >/dev/null 2>&1 && bad "on refused while a live claude holds the session id" "on accepted while a live claude holds the id" || ok "on refused while a live claude holds the session id"
tm rename-session -t "=moved" "das-$id"

echo "== busy"
touch "$HOME/fake-busy"; flagged
errof off "$id" | seen 'busy: claude is working' && ok "off refused: claude busy" || bad "off refused: claude busy" "off not refused while busy"
rm -f "$HOME/fake-busy"; flagged
tm new-window -t "=das-$id:" -- sleep 300
sleep 0.5
errof off "$id" | seen 'runs sleep' && ok "off refused: another pane runs sleep" || bad "off refused: another pane runs sleep" "off not refused for a running pane"
asctl off "$id" --force >/dev/null && ok "off --force" || bad "off --force" "off --force failed"
tm has-session -t "=das-$id" 2>/dev/null && bad "--force closed it all" "tmux session still there after --force" || ok "--force closed it all"
ex=$(cut -d' ' -f1 "$HOME/.local/state/agent-session-control/exit/$id" 2>/dev/null)
[ "$ex" = 143 ] && ok "the wrapper recorded exit 143 (SIGTERM)" || bad "the wrapper recorded exit 143 (SIGTERM)" "exit record: ${ex:-none}"

echo "== exact names, trust prompt, rename, mode"
tm new-session -d -s "das-${id}x" -- sleep 300
asctl on "$id" >/dev/null && ok "on while a longer-named session das-<id>x exists" || bad "on while a longer-named session das-<id>x exists" "on refused by a longer name"
asctl off "$id" >/dev/null
tm has-session -t "=das-${id}x" 2>/dev/null && ok "off left das-<id>x alone" || bad "off left das-<id>x alone" "off killed das-${id}x"
tm kill-session -t "=das-${id}x"
asctl fav "$(cat /proc/sys/kernel/random/uuid)" >/dev/null 2>&1 && bad "fav of an unknown session id refused" "fav of an unknown session id accepted" || ok "fav of an unknown session id refused"
SID2=22222222-3333-4444-8555-666666666666
mkdir -p "$HOME/talk"  # in the home: asctl trusts only a folder New session would take
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n{"type":"agent-name","agentName":"Old Talk"}\n' "$HOME/talk" "$SID2" > "$(tnew "$SID2" "$HOME/talk")"
asctl fav "$SID2" >/dev/null && ok "fav of a past conversation" || bad "fav of a past conversation" "fav of a past conversation failed"
id2=$(jq -r --arg s "$SID2" '.entries[] | select(.session_id == $s) | .id4' "$REG")
[ "$(jqe ".entries[\"$id2\"].tmux")" = "old-talk-$id2" ] && ok "named from its title: old-talk-<id>" || bad "named from its title: old-talk-<id>" "name: $(jqe ".entries[\"$id2\"].tmux")"
touch "$HOME/fake-quote-above"  # a transcript above the prompt quotes its Yes, selected
out=$(asctl on "$id2") && seen "^waiting: old-talk-$id2: its claude waits: Claude Code asks whether to trust $HOME/talk, not answered" <<<"$out" \
	&& [ "$(jqe ".entries[\"$id2\"].awaiting_trust.mode")" = auto ] && ! grep -q 'trust: ' "$HOME/claude-args.log" \
	&& ok "on in a folder not trusted yet: its claude left at the prompt, marked, nothing answered" || bad "on in a folder not trusted yet: its claude left at the prompt, marked, nothing answered" "on: $out / $(jqe ".entries[\"$id2\"].awaiting_trust")"
asctl trust "$id2" >/dev/null && grep -q 'trust: yes' "$HOME/claude-args.log" && claude_now "old-talk-$id2" >/dev/null \
	&& ok "trust: the prompt answered yes (Down, check, Enter), its claude up" || bad "trust: the prompt answered yes (Down, check, Enter), its claude up" "trust: $(grep 'trust: ' "$HOME/claude-args.log")"
rm -f "$HOME/fake-quote-above"
asctl off "$id2" >/dev/null
asctl rename "$id2" chat >/dev/null && [ "$(jqe ".entries[\"$id2\"].tmux")" = "chat-$id2" ] && ok "rename" || bad "rename" "rename failed"
asctl rename "$id2" 'Bad Name' >/dev/null 2>&1 && bad "a bad name refused" "a bad name accepted" || ok "a bad name refused"
asctl mode "$id2" skip >/dev/null && asctl on "$id2" >/dev/null
lastargs | seen -- '--permission-mode bypassPermissions' && ok "mode skip starts with bypassPermissions" || bad "mode skip starts with bypassPermissions" "mode skip not passed"
asctl off "$id2" >/dev/null
asctl mode "$id2" sudo >/dev/null 2>&1 && bad "an unknown mode refused" "an unknown mode accepted" || ok "an unknown mode refused"
# A start follows the mode the conversation last ran in (its transcript's last permissionMode).
pm() { printf '{"type":"%s","permissionMode":"%s","sessionId":"%s"}\n' "${2:-permission-mode}" "$1" "$SID2" >> "$(tfile "$SID2")"; }
started_with() { asctl on "$id2" >/dev/null; lastargs | grep -o -- '--permission-mode [A-Za-z]*' | cut -d' ' -f2; asctl off "$id2" --force >/dev/null; }
pm acceptEdits; [ "$(started_with)" = acceptEdits ] && ok "mode: follows the transcript (acceptEdits, set inside claude)" || bad "mode: follows the transcript (acceptEdits, set inside claude)" "mode not followed"
pm bypassPermissions; [ "$(started_with)" = bypassPermissions ] && ok "mode: last ran in skip, the favorite set to skip: skip" || bad "mode: last ran in skip, the favorite set to skip: skip" "skip with mode skip"
asctl mode "$id2" auto >/dev/null
[ "$(started_with)" = bypassPermissions ] && ok "mode: last ran in skip, the favorite set to auto: skip (kept)" || bad "mode: last ran in skip, the favorite set to auto: skip (kept)" "skip not kept"
pm plan; [ "$(started_with)" = plan ] && ok "mode: plan is followed too" || bad "mode: plan is followed too" "plan not followed"
pm default; [ "$(started_with)" = manual ] && ok "mode: default (manual's old name) starts as manual" || bad "mode: default (manual's old name) starts as manual" "default not mapped"
pm sudo; [ "$(started_with)" = auto ] && ok "mode: one not known here: its own mode" || bad "mode: one not known here: its own mode" "an unknown mode passed on"
pm manual user; [ "$(started_with)" = manual ] && ok "mode: the last message's permissionMode counts too" || bad "mode: the last message's permissionMode counts too" "message mode not followed"
# The mode a running claude is in: the transcript's, unless written before it started (claude
# writes its mode only with a message), then the --permission-mode it was started with.
modenow() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, live
print(next(cli.mode_now(s) for s in live.live() if s["session_id"] == sys.argv[2]))' "$REPO" "$SID2"; }
ts() { printf '{"type":"user","timestamp":"%s","sessionId":"%s"}\n' "$1" "$SID2" >> "$(tfile "$SID2")"; }
pm acceptEdits; asctl on "$id2" >/dev/null
claude_in "chat-$id2" >/dev/null && ok "mode now: claude up after on" || bad "mode now: claude up after on" "no claude in chat-$id2"
ts 2020-01-01T00:00:00.000Z; pm bypassPermissions
[ "$(modenow)" = acceptEdits ] && ok "mode now: a record from before the start: the start's mode" || bad "mode now: a record from before the start: the start's mode" "mode now: $(modenow)"
ts "$(date -u -d '+5 sec' +%Y-%m-%dT%H:%M:%S.000Z)"; pm dontAsk
[ "$(modenow)" = dontAsk ] && ok "mode now: a record since the start: the transcript's" || bad "mode now: a record since the start: the transcript's" "mode now, newer: $(modenow)"
asctl off "$id2" --force >/dev/null
pm manual user
}

case_shared_stale() {
# Setup: as main has it at this point, a favorite (id), started and then off.
server_up
SS=22222222-3333-4444-8555-00000000003a
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SS" > "$(tnew "$SS" "$W")"
asctl fav "$SS" --name das >/dev/null || stop "a favorite for the shared session tests"
id=$(jq -r --arg s "$SS" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl on "$id" >/dev/null && claude_in "das-$id" >/dev/null || stop "the favorite started"
asctl off "$id" >/dev/null || stop "the favorite off"
echo "== shared session, stale files, locks, a broken registry"
tm new-session -d -s shared -c "$W" -- "$ASC_CLAUDE" --session-id 33333333-4444-4555-8666-777777777777
tm split-window -t "=shared:" -- sleep 300
p3=$(claude_in shared) || stop "a claude in shared"
asctl fav "$p3" >/dev/null 2>&1 && bad "fav refused: shares its tmux session with another pane" "fav of a claude sharing its session accepted" || ok "fav refused: shares its tmux session with another pane"
asctl fav "$p3" --whole-session >/dev/null && ok "fav --whole-session accepted" || bad "fav --whole-session accepted" "fav --whole-session failed"
kill -KILL "$p3"; sleep 0.5
[ -f "$HOME/.claude/sessions/$p3.json" ] && ok "SIGKILL leaves the session file (as Claude Code does)" || bad "SIGKILL leaves the session file (as Claude Code does)" "the fake removed its file on SIGKILL"
asctl live | seen 33333333 && bad "live ignores a stale file (PID check)" "live lists a dead claude from its stale file" || ok "live ignores a stale file (PID check)"
printf '{"pid":%s,"sessionId":"not-a-uuid","cwd":"/"}\n' $$ > "$HOME/.claude/sessions/$$.json"
asctl live | seen 'unknown format' && ok "live reports a session file in an unknown format" || bad "live reports a session file in an unknown format" "unknown format not reported"
rm -f "$HOME/.claude/sessions/$$.json"
(flock 9; sleep 3) 9>"$HOME/.local/state/agent-session-control/locks/$id" &
sleep 0.3
errof on "$id" | seen 'being started or stopped' && ok "on refused while another asctl holds the entry" || bad "on refused while another asctl holds the entry" "entry lock not honoured"
wait
cp "$REG" "$T/reg.bak"; printf '{"entries": [' > "$REG"
errof list | seen 'is not valid JSON' && ok "a broken registry refused, with a clear message" || bad "a broken registry refused, with a clear message" "a broken registry not refused cleanly"
asctl forget "$id" >/dev/null 2>&1; [ "$(cat "$REG")" = '{"entries": [' ] && ok "a broken registry left unchanged" || bad "a broken registry left unchanged" "a broken registry was overwritten"
cp "$T/reg.bak" "$REG"
asctl forget "$id" >/dev/null && ! jq -e ".entries[\"$id\"]" "$REG" >/dev/null && ok "forget" || bad "forget" "forget failed"

echo "== PID checks, exact kill"
tm new-session -d -s solo -c "$W" -- "$ASC_CLAUDE" --session-id 44444444-5555-4666-8777-888888888888
p4=$(claude_in solo) || stop "a claude in solo"
asctl fav "$p4" --name solo >/dev/null; id4=$(jq -r '.entries[] | select(.name == "solo") | .id4' "$REG")
asctl off "$id4" >/dev/null
tm new-session -d -s "solo-${id4}x" -- sleep 300
asctl off "$id4" --force >/dev/null
tm has-session -t "=solo-${id4}x" 2>/dev/null && ok "off of a stopped entry left solo-<id>x alone" || bad "off of a stopped entry left solo-<id>x alone" "off of a stopped entry killed solo-${id4}x"

echo "== off never reaches outside its own tmux session"
asctl on "$id4" >/dev/null 2>&1 || true
p5=$(claude_in "solo-$id4") && ok "on: claude up in solo-<id>" || bad "on: claude up in solo-<id>" "no claude in solo-$id4"
tm rename-session -t "=solo-$id4" userwork; tm new-window -t "=userwork:" -- sleep 300
errof off "$id4" | seen 'runs outside its tmux session' && ok "off refused: its claude now runs in another session" || bad "off refused: its claude now runs in another session" "off acted outside its tmux session"
kill -0 "$p5" 2>/dev/null && ok "that claude still runs" || bad "that claude still runs" "that claude was killed"
errof off "$id4" --force | seen 'runs outside' && ok "--force does not reach outside either" || bad "--force does not reach outside either" "--force reached outside"
cp "$HOME/.claude/sessions/$p5.json" "$HOME/.claude/sessions/1.json"
[ "$(asctl live | grep -c "^ *$p5 ")" = 1 ] && ok "a copied session file (wrong file name) is not a second live claude" || bad "a copied session file (wrong file name) is not a second live claude" "a copied session file counted"
rm -f "$HOME/.claude/sessions/1.json"
tm kill-session -t =userwork
}

# The setup of the guards cases, each with a conversation of its own (SID2): as main has it at this
# point, a favorite of a past conversation (id2), off, named chat, in a trusted folder.
#   chat_setup <SID2>
chat_setup() {
server_up
SID2=$1
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SID2" > "$(tnew "$SID2" "$W")"
asctl fav "$SID2" --name chat >/dev/null || stop "a favorite for the guards"
id2=$(jq -r --arg s "$SID2" '.entries[] | select(.session_id == $s) | .id4' "$REG")
}

# shellcheck disable=SC2329  # helpers run only through poll
case_guards() {
chat_setup 22222222-3333-4444-8555-000000000035
echo "== busy: a second claude in the session"
tm new-session -d -s duo -c "$W" -- "$ASC_CLAUDE" --session-id 77777777-8888-4999-8aaa-bbbbbbbbbbbb
p6=$(claude_in duo) || stop "a claude in duo"
tm new-window -t "=duo:" -c "$W" -- "$ASC_CLAUDE" --session-id 88888888-9999-4aaa-8bbb-cccccccccccc
sleep 1; asctl fav "$p6" --name duo --whole-session >/dev/null; id6=$(jq -r '.entries[] | select(.name == "duo") | .id4' "$REG")
touch "$HOME/fake-busy"; flagged
errof off "$id6" | seen 'is working' && ok "off refused: a second claude in the session is working" || bad "off refused: a second claude in the session is working" "off ignored a busy second claude"
rm -f "$HOME/fake-busy"; asctl off "$id6" --force >/dev/null
echo "== a session file asctl cannot read"
"$FAKE_BASH" -c 'sleep 300; true' >/dev/null 2>&1 & sp=$!
sleep 0.3; printf '{"pid": %s, "sessionId": "%s"' "$sp" "$SID" > "$HOME/.claude/sessions/$sp.json"
errof on "$id2" | seen 'cannot read' && ok "on refused: an unreadable session file of a running claude" || bad "on refused: an unreadable session file of a running claude" "on ignored an unreadable session file"
kill $(pgrep -P "$sp") "$sp"; wait "$sp" 2>/dev/null; rm -f "$HOME/.claude/sessions/$sp.json"
sleep 300 >/dev/null 2>&1 & np=$!
printf '{"pid": %s, "sessionId": "%s"' "$np" "$SID2" > "$HOME/.claude/sessions/$np.json"
errof on "$id2" | seen 'cannot read' && ok "on refused: an unreadable session file names its session id" || bad "on refused: an unreadable session file names its session id" "on ignored an unreadable file naming its session id"
kill "$np"; wait "$np" 2>/dev/null; rm -f "$HOME/.claude/sessions/$np.json"
echo "== PID checks: start time, name, machine"
"$FAKE_BASH" -c 'sleep 300; true' >/dev/null 2>&1 & sp=$!
sleep 300 >/dev/null 2>&1 & np=$!
sleep 0.3
sfile "$sp" aaaaaaaa-0000-4000-8000-000000000001 "$(start_of "$sp")"
asctl live | seen aaaaaaaa && ok "a claude with its own start time is live" || bad "a claude with its own start time is live" "a claude with its own start time is not live"
sfile "$sp" aaaaaaaa-0000-4000-8000-000000000002 1
asctl live | seen aaaaaaaa && bad "a reused PID (other start time) is not live" "a reused PID (other start time) counted" || ok "a reused PID (other start time) is not live"
sfile "$sp" aaaaaaaa-0000-4000-8000-000000000003 "$(start_of "$sp")" ',"pidDomain":"linux:other:pid:[1]"'
asctl live | seen aaaaaaaa && bad "a file from another machine (right PID and start) is not live" "a file from another machine counted" || ok "a file from another machine (right PID and start) is not live"
sfile "$np" aaaaaaaa-0000-4000-8000-000000000004 "$(start_of "$np")"
asctl live | seen aaaaaaaa && bad "a process not named claude is not live" "a process not named claude counted" || ok "a process not named claude is not live"
sfile "$sp" "$SID2" 1
errof on "$id2" | seen 'cannot read or check' && ok "on refused: a well-formed file of a running claude does not check out" || bad "on refused: a well-formed file of a running claude does not check out" "on ignored a file of a running claude that does not check out"
kill $(pgrep -P "$sp") "$sp" "$np"; wait "$sp" "$np" 2>/dev/null; rm -f "$HOME/.claude/sessions/$sp.json" "$HOME/.claude/sessions/$np.json"
echo "== a background job: Claude Code's version binary, shown in a favorite's pane"
mkdir -p "$T/versions"; cp "$(command -v bash)" "$T/versions/2.1.316"
( exec -a claude "$T/versions/2.1.316" -c 'sleep 300; true' ) >/dev/null 2>&1 & jp=$!
( exec -a other "$T/versions/2.1.316" -c 'sleep 300; true' ) >/dev/null 2>&1 & op=$!
JS=cccccccc-0000-4000-8000-000000000001; sleep 0.3
sfile "$jp" "$JS" "$(start_of "$jp")" ',"kind":"bg","jobId":"cccc0001","status":"idle"'
sfile "$op" cccccccc-0000-4000-8000-000000000002 "$(start_of "$op")"
asctl live | seen "$JS" && ok "a background job (a version binary run as claude) is live" || bad "a background job (a version binary run as claude) is live" "a background job is not live"
asctl live | seen cccccccc-0000-4000-8000-000000000002 && bad "a version-named process not run as claude is not live" "a version-named process not run as claude counted" || ok "a version-named process not run as claude is not live"
PS7=dddddddd-aaaa-4bbb-8ccc-000000000007
tm new-session -d -s park -c "$W" -- "$ASC_CLAUDE" --session-id "$PS7"
p7=$(claude_in park) || stop "a claude in park"
asctl fav "$p7" --name park >/dev/null; id7=$(jq -r '.entries[] | select(.name == "park") | .id4' "$REG")
echo cccc0001 > "$HOME/fake-parked-$PS7"; sleep 0.8
asctl live | grep "$JS" | seen "fav=$id7 *park-$id7 .*shown by claude $p7" && ok "the job takes the pane of the claude showing it" || bad "the job takes the pane of the claude showing it" "job not in the pane: $(asctl live)"
asctl live | seen "^ *$p7 " && bad "the claude showing a job is not listed apart" "the claude showing a job listed as well" || ok "the claude showing a job is not listed apart"
asctl list | seen "park-$id7 *on " && ok "its favorite is on" || bad "its favorite is on" "favorite with a job: $(asctl list | grep park)"
sfile "$jp" "$JS" "$(start_of "$jp")" ',"kind":"bg","jobId":"cccc0001","status":"busy"'
errof off "$id7" | seen 'is working' && ok "off refused: the job is working" || bad "off refused: the job is working" "off ignored a working job"
errof restart "$id7" | seen 'background job' && ok "restart refused: its pane shows a background job" || bad "restart refused: its pane shows a background job" "restart with a job: $(errof restart "$id7")"
sfile "$jp" "$JS" "$(start_of "$jp")" ',"kind":"bg","jobId":"cccc0001","status":"idle"'
EVF="$HOME/.local/state/agent-session-control/events.jsonl"; offs() { jq -s '[.[] | select(.kind == "off")] | length' "$EVF"; }
c7=$(offs); o=$(asctl off "$id7"); st=$(ps -o stat= -p "$p7")  # ended: gone, or a zombie not yet collected
[ "$(offs)" = $((c7 + 1)) ] && tail -1 "$EVF" | seen 'runs on in Claude Code' && ok "off with a job: one off event, the job named in it" || bad "off with a job: one off event, the job named in it" "off events with a job: $c7 then $(offs)"
[[ -z $st || $st == Z* ]] && kill -0 "$jp" 2>/dev/null && seen 'runs on in Claude Code' <<<"$o" && ok "off ends the claude in the pane, not the job (and says so)" || bad "off ends the claude in the pane, not the job (and says so)" "off with a job: $o"
# a job's daemon can be a child of the claude that started it, so inside its pane
tm new-session -d -s daemonhome -- bash -c "exec -a claude '$T/versions/2.1.316' -c 'sleep 300; true'"
daemon_up() { dp=$(tm list-panes -t "=daemonhome:" -F '#{pane_pid}'); [ "$(cat /proc/"$dp"/comm 2>/dev/null)" = 2.1.316 ]; }
poll 2 daemon_up || stop "a version binary in daemonhome's pane"
sfile "$dp" cccccccc-0000-4000-8000-000000000003 "$(start_of "$dp")" ',"kind":"bg","jobId":"cccc0003","status":"idle"'
asctl live | grep cccccccc-0000-4000-8000-000000000003 | seen '(not in tmux)' && ok "a job under a pane, shown by no claude, is in no pane" || bad "a job under a pane, shown by no claude, is in no pane" "a job took a pane by ancestry: $(asctl live)"
tm kill-session -t =daemonhome; rm -f "$HOME/.claude/sessions/$dp.json"
kill $(pgrep -P "$jp") $(pgrep -P "$op") "$jp" "$op"; wait "$jp" "$op" 2>/dev/null
rm -f "$HOME/.claude/sessions/$jp.json" "$HOME/.claude/sessions/$op.json" "$HOME/fake-parked-$PS7"
echo "== busy: a claude asctl cannot read; trust text in a transcript"
asctl on "$id6" >/dev/null && claude_in "duo-$id6" >/dev/null && ok "on: claude up in duo-<id>" || bad "on: claude up in duo-<id>" "no claude in duo-$id6"
tm new-window -t "=duo-$id6:" -- "$FAKE_BASH" -c 'sleep 300; true'
sleep 0.5
errof off "$id6" | seen 'runs a claude asctl cannot read' && ok "off refused: a pane runs a claude with no session file" || bad "off refused: a pane runs a claude with no session file" "off ignored a claude with no session file"
tm new-window -t "=duo-$id6:" -c "$W" -- "$ASC_CLAUDE" --session-id 99999999-aaaa-4bbb-8ccc-dddddddddddd
poll 5 live_has 99999999 && ok "live: a claude in another window of a favorite's session" || bad "live: a claude in another window of a favorite's session" "not listed: $(asctl live)"
errof fav 99999999-aaaa-4bbb-8ccc-dddddddddddd --whole-session | seen "tmux session of favorite $id6" && ok "fav refused: the claude runs in another favorite's tmux session" || bad "fav refused: the claude runs in another favorite's tmux session" "fav took over another favorite's tmux session"
asctl off "$id6" --force >/dev/null
touch "$HOME/fake-quote"
out=$(asctl on "$id6") && seen "^on: duo-$id6 " <<<"$out" && [ "$(jqe ".entries[\"$id6\"].awaiting_trust")" = null ] \
	&& ok "on with the trust prompt quoted in a transcript: its claude up, not taken for the prompt" || bad "on with the trust prompt quoted in a transcript: its claude up, not taken for the prompt" "on with a quoted prompt: $out"
grep -q 'quote: got a key' "$HOME/claude-args.log" && bad "no key pressed at a quoted trust prompt" "asctl pressed keys at a quoted trust prompt" || ok "no key pressed at a quoted trust prompt"
rm -f "$HOME/fake-quote"; asctl off "$id6" --force >/dev/null
}

case_on_gates() {
chat_setup 22222222-3333-4444-8555-000000000039
echo "== a folder name with tmux format characters"
SID3=33333333-aaaa-4bbb-8ccc-eeeeeeeeeeee
W3="$T/w#{pane_id}#(true)"; mkdir -p "$W3"; printf '%s\n' "$W3" >> "$HOME/fake-trusted"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W3" "$SID3" > "$(tnew "$SID3" "$W3")"
asctl fav "$SID3" --name fmt >/dev/null; id7=$(jq -r '.entries[] | select(.name == "fmt") | .id4' "$REG")
asctl on "$id7" >/dev/null && grep -qF "cwd=$W3 " "$HOME/claude-args.log" && ok "claude started in the literal folder (tmux formats not expanded)" || bad "claude started in the literal folder (tmux formats not expanded)" "the folder was expanded by tmux: $(lastargs)"
lastargs | seen -- "--resume $SID3 " && ok "a conversation with a transcript: started with --resume" || bad "a conversation with a transcript: started with --resume" "wrong args: $(lastargs)"
asctl off "$id7" --force >/dev/null

echo "== a claude that ends at once"
touch "$HOME/fake-exit-at-once"
# "in seconds": 10 s is this test's ceiling (asctl's own wait for a claude is 40 s)
t0=$(date +%s); out=$({ timeout 10 "$REPO/bin/asctl" on "$id2" >/dev/null; } 2>&1); t1=$(date +%s)
rm -f "$HOME/fake-exit-at-once"
seen "^asctl: chat-$id2: tmux session started, but claude exited 3 [0-9]* s after it started" <<<"$out" && [ $((t1 - t0)) -lt 10 ] \
	&& ok "on, a claude that ends at once: said in seconds on stderr, with its exit" || bad "on, a claude that ends at once: said in seconds on stderr, with its exit" "after $((t1 - t0)) s: $out"
xf="$HOME/.local/state/agent-session-control/exit/$id2"
sx() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry; print(cli.started_exit(registry.find(registry.load(), sys.argv[2])))' "$REPO" "$id2"; }
a=$(sx); read -r xc xt xb _ < "$xf"; echo "$xc $xt $xb 1" > "$xf"; b=$(sx)
[[ $a == "(3, "* && $b == None ]] && ok "an exit record of another pane (one the session before wrote late) is not this start's" || bad "an exit record of another pane (one the session before wrote late) is not this start's" "this pane's: $a; another's: $b"
asctl off "$id2" --force >/dev/null

echo "== memory gate"
mem 32000000 1600000
out=$(errof on "$id2")
seen 'memory: 5.0% available, a start needs 20%' <<<"$out" && ! tm has-session -t "=chat-$id2" 2>/dev/null && ok "on refused below 20% available, nothing started" || bad "on refused below 20% available, nothing started" "on below 20%: $out"
mem 4000000 850000
out=$(errof on "$id2")
seen 'would leave 5.9% available, under 15%' <<<"$out" && ok "on refused when the start would leave under 15% (600 MB expected)" || bad "on refused when the start would leave under 15% (600 MB expected)" "on leaving too little: $out"
asctl on "$id2" --force-memory >/dev/null && ok "on --force-memory starts anyway" || bad "on --force-memory starts anyway" "on --force-memory failed"
asctl off "$id2" --force >/dev/null
mem 32000000 16000000
echo "== the start limit (asctl start-limit)"
asctl start-limit | seen -x 'start limit: 80% used (the default)' && ok "start-limit with no value: the default, said so" || bad "start-limit with no value: the default, said so" "start-limit: $(asctl start-limit)"
before=$(jq -c '.settings // null' "$REG"); n=0
for v in 55 90 62 59 86 100 0 080 060 8O abc "" 60.0 " 60" 6 -60 60x; do errof start-limit "$v" | seen -F 'start limit: 60, 65, 70, 75, 80, 85 (% used) or default' && n=$((n + 1)); done
[ "$n" = 17 ] && [ "$(jq -c '.settings // null' "$REG")" = "$before" ] && ok "start-limit 55, 90, 62, 59, 86, 100, 0, 080, 060, 8O, abc, empty, 60.0, ' 60', 6, -60, 60x: refused, nothing changed" \
	|| bad "start-limit 55, 90, 62, 59, 86, 100, 0, 080, 060, 8O, abc, empty, 60.0, ' 60', 6, -60, 60x: refused, nothing changed" "refused $n of 17; settings $before -> $(jq -c '.settings // null' "$REG")"
asctl start-limit 60 | seen -x 'start limit: 60% used: a start needs 40% of memory available' && [ "$(jqe .settings.start_limit)" = 60 ] \
	&& last setting | jq -e '.text == "start limit 60% used" and .by == "cli"' >/dev/null && asctl start-limit | seen -x 'start limit: 60% used' \
	&& ok "start-limit 60: kept, said, logged" || bad "start-limit 60: kept, said, logged" "60: $(jq -c .settings "$REG") / $(last setting)"
# memory.gate at each edge (a claude of 1 kB expected, so only the start rule speaks; 32,000,000 kB in all)
gate() { mem 32000000 "$1"; python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import memory; print(memory.gate(1))' "$REPO"; }
[ -z "$(gate 12800000)" ] && [ "$(gate 12799999)" = "memory: 40.0% available, a start needs 40%" ] \
	&& ok "limit 60: a start at 40.0% available exactly, refused just under" || bad "limit 60: a start at 40.0% available exactly, refused just under" "40%: $(gate 12800000) / $(gate 12799999)"
mem 32000000 12480000; seen -F 'memory: 39.0% available, a start needs 40% (asctl on' <<<"$(errof on "$id2")" && ! tm has-session -t "=chat-$id2" 2>/dev/null \
	&& ok "asctl on follows the limit (60: refused at 39%), nothing started" || bad "asctl on follows the limit (60: refused at 39%), nothing started" "on at 39%: $(errof on "$id2")"
asctl start-limit 85 >/dev/null
[ "$(gate 4799999)" = "memory: 15.0% available, a start needs 15%" ] && gate 4800000 | seen 'would leave 15.0% available, under 15%' && [ -z "$(gate 4800001)" ] \
	&& ok "limit 85: just under 15% refused by it; at 15% the room left after the start decides (under 15%: refused)" || bad "limit 85: just under 15% refused by it; at 15% the room left after the start decides (under 15%: refused)" "15%: $(gate 4799999) / $(gate 4800000) / $(gate 4800001)"
asctl start-limit default | seen -x 'start limit: 80% used: a start needs 20% of memory available' && jq -e '.settings | has("start_limit") | not' "$REG" >/dev/null \
	&& last setting | jq -e '.text == "start limit 80% used (the default)"' >/dev/null && [ -z "$(gate 6400000)" ] && [ "$(gate 6399999)" = "memory: 20.0% available, a start needs 20%" ] \
	&& ok "start-limit default: dropped from the registry, 20% again at its edge" || bad "start-limit default: dropped from the registry, 20% again at its edge" "default: $(jq -c .settings "$REG") / $(gate 6400000) / $(gate 6399999)"
asctl start-limit 75 >/dev/null; asctl start-limit 80 >/dev/null; jq -e '.settings | has("start_limit") | not' "$REG" >/dev/null \
	&& ok "start-limit 80: the default, not kept" || bad "start-limit 80: the default, not kept" "80: $(jq -c .settings "$REG")"
# a start limit the registry holds that is none of them: the default; one it cannot read: the default too, no error
lim() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from asc import memory, registry
with registry.changing() as d: d["settings"] = json.loads(sys.argv[2])
print(memory.start_limit(), memory.start_pct())' "$REPO" "$1"; }
n=0; for s in '{"start_limit": "70"}' '{"start_limit": 70.0}' '{"start_limit": true}' '{"start_limit": 90}' '{"start_limit": 62}' '{"start_limit": null}' '[70]' '"70"' 'null' '{}'; do
	[ "$(lim "$s")" = "80 20" ] && n=$((n + 1)); done
[ "$n" = 10 ] && [ "$(lim '{"start_limit": 85}')" = "85 15" ] && ok "a saved limit that is none of 60..85 by 5 (a string, 70.0, true, 90, 62, null), or settings not an object: the default" \
	|| bad "a saved limit that is none of 60..85 by 5 (a string, 70.0, true, 90, 62, null), or settings not an object: the default" "$n of 10"
lim '[70]' >/dev/null; asctl start-limit 65 >/dev/null && [ "$(jq -c .settings "$REG")" = '{"start_limit":65}' ] \
	&& ok "start-limit over settings that are not an object: they become one" || bad "start-limit over settings that are not an object: they become one" "settings: $(jq -c .settings "$REG")"
cp "$REG" "$T/reg.keep"; echo '{not json' > "$REG"
r=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import memory; print(memory.start_limit())' "$REPO" 2>&1); cp "$T/reg.keep" "$REG"
[ "$r" = 80 ] && ok "a registry that cannot be read: the default limit, no error" || bad "a registry that cannot be read: the default limit, no error" "got: $r"
# memory.steady follows it (samples at 35% available: enough for 70 (30%), not for 60 (40%))
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import memory, registry
b = memory.boot_id(); S = lambda t: {"t": t, "boot": b, "avail_pct": 35, "oom_kill": 0, "psi_full_us": 0, "pswpin": 0, "pswpout": 0}
xs = [S(1000 + 30 * i) for i in range(12)]
def at(v):
    with registry.changing() as d: d["settings"] = {"start_limit": v}
    return memory.steady(xs, now=1340)
assert at(65) == "" and at(60) == "memory: down to 35% available in the last 2 min (a start needs 40% steady)", (at(65), at(60))
assert memory.steady(xs, now=1340, pct=20) == ""
with registry.changing() as d: d["settings"] = {}' "$REPO" \
	&& ok "steady follows the limit (35% available: steady for 65, not for 60); a pct given wins" || bad "steady follows the limit (35% available: steady for 65, not for 60); a pct given wins" "steady and the limit"
mem 32000000 16000000
echo "== rc, resurrect, note"
asctl rc "$id2" on --title "My chat" >/dev/null && [ "$(jqe ".entries[\"$id2\"].rc")" = true ] && [ "$(jqe ".entries[\"$id2\"].rc_title")" = "My chat" ] && ok "rc on with a title" || bad "rc on with a title" "rc on failed"
asctl on "$id2" >/dev/null; lastargs | seen -- '--remote-control My chat' && ok "started with --remote-control and its title" || bad "started with --remote-control and its title" "rc not passed: $(lastargs)"
asctl off "$id2" --force >/dev/null
asctl rc "$id2" off >/dev/null; asctl on "$id2" >/dev/null
lastargs | seen -- '--remote-control' && bad "rc off: no --remote-control" "rc off still passed --remote-control" || ok "rc off: no --remote-control"
asctl rc "$id2" off --next-start >/dev/null  # the tests below start from rc off
asctl off "$id2" --force >/dev/null
asctl rc "$id2" on --title=-x >/dev/null 2>&1 && bad "a title starting with - refused (claude would read an option)" "a title starting with - accepted" || ok "a title starting with - refused (claude would read an option)"
asctl rc "$id2" on --title "$(printf 'a\tb')" >/dev/null 2>&1 && bad "a title with a control character refused" "a title with a control character accepted" || ok "a title with a control character refused"
asctl resurrect "$id2" on >/dev/null && [ "$(jqe ".entries[\"$id2\"].resurrect")" = true ] && [ "$(jqe ".entries[\"$id2\"].rc")" = true ] && ok "resurrect on turns rc on" || bad "resurrect on turns rc on" "resurrect on did not turn rc on"
asctl rc "$id2" off >/dev/null && [ "$(jqe ".entries[\"$id2\"].resurrect")" = true ] && ok "rc can still be turned off by hand" || bad "rc can still be turned off by hand" "rc off changed resurrect"
arg=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry; e = registry.find(registry.load(), sys.argv[2]); print(" ".join(cli.claude_argv(e, resurrect=True)), "|", " ".join(cli.claude_argv(e)))' "$REPO" "$id2")
[[ ${arg%%|*} == *--remote-control* && ${arg#*|} != *--remote-control* ]] && ok "a resurrect start always has rc; a manual one follows the toggle" || bad "a resurrect start always has rc; a manual one follows the toggle" "resurrect rc rule: $arg"
asctl note "$id2" "talks to the API" >/dev/null && [ "$(jqe ".entries[\"$id2\"].note")" = "talks to the API" ] && ok "note" || bad "note" "note failed"
asctl note "$id2" "$(head -c 501 /dev/zero | tr '\0' x)" >/dev/null 2>&1 && bad "a note over 500 characters refused" "a note over 500 characters accepted" || ok "a note over 500 characters refused"
asctl note "$id2" -- "-starts with a dash" >/dev/null && ok "a note may start with -" || bad "a note may start with -" "a note starting with - refused"
}

# A favorite whose conversation Claude Code's cleanup deleted (its transcript gone after asctl saw
# it): a start refused and said, not a new empty conversation in its place; asctl list says so;
# on --new starts a new one; boot refuses it too; the watcher marks a transcript it finds.
case_gone() {
server_up
SG=22222222-3333-4444-8555-000000000041
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SG" > "$(tnew "$SG" "$W")"
asctl fav "$SG" --name gone >/dev/null || stop "a favorite whose conversation goes"
idg=$(jq -r --arg s "$SG" '.entries[] | select(.session_id == $s) | .id4' "$REG")
echo "== a conversation deleted by Claude Code's cleanup"
[ "$(jqe ".entries[\"$idg\"].transcript_seen")" = "$SG" ] && ok "fav: a conversation with a transcript is marked seen" || bad "fav: a conversation with a transcript is marked seen" "seen: $(jqe ".entries[\"$idg\"].transcript_seen")"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].pop("transcript_seen")' "$REPO" "$idg"
asctl on "$idg" >/dev/null && lastargs | seen -- "--resume $SG " && [ "$(jqe ".entries[\"$idg\"].transcript_seen")" = "$SG" ] \
	&& ok "on, resumed: marked seen" || bad "on, resumed: marked seen" "on: $(lastargs) / seen $(jqe ".entries[\"$idg\"].transcript_seen")"
asctl off "$idg" --force >/dev/null
rm -f "$(tfile "$SG")"; n0=$(grep -c ' args=' "$HOME/claude-args.log")
asctl list | seen "^$idg  gone-$idg .*off (conversation deleted)" && ok "list: (conversation deleted)" || bad "list: (conversation deleted)" "list: $(asctl list | grep "$idg")"
out=$(errof on "$idg")
seen -F "asctl: its conversation is gone: Claude Code no longer has its transcript (its cleanup deletes one not used for cleanupPeriodDays, 30 by default; or it was deleted by hand). asctl on $idg --new starts a new conversation under the same name; asctl forget $idg removes it" <<<"$out" \
	&& [ "$(grep -c ' args=' "$HOME/claude-args.log")" = "$n0" ] && ! tm has-session -t "=gone-$idg" 2>/dev/null && [ "$(jqe ".entries[\"$idg\"].want_on")" = false ] \
	&& ok "on, its conversation gone: refused, said, nothing started, still off" || bad "on, its conversation gone: refused, said, nothing started, still off" "on: $out"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import boot, registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(resurrect=True, want_on=True)
assert boot._start(registry.find(registry.load(), sys.argv[2]), []) is None' "$REPO" "$idg" \
	&& last refused | jq -e '.text | startswith("boot: its conversation is gone")' >/dev/null && [ "$(grep -c ' args=' "$HOME/claude-args.log")" = "$n0" ] \
	&& ok "boot: refused, logged, nothing started" || bad "boot: refused, logged, nothing started" "boot: $(last refused)"
asctl on "$idg" --new >/dev/null && lastargs | seen -- "--session-id $SG " && jq -e --arg i "$idg" '.entries[$i] | has("transcript_seen") | not' "$REG" >/dev/null \
	&& ! asctl list | seen 'conversation deleted' && ok "on --new: a new conversation on its id (--session-id), no longer marked" || bad "on --new: a new conversation on its id (--session-id), no longer marked" "--new: $(lastargs) / $(jq -c --arg i "$idg" '.entries[$i]' "$REG")"
asctl off "$idg" --force >/dev/null
errof on "$idg" --new | seen -F "asctl: --new is only for a favorite whose conversation is gone, and this one's is not (asctl on $idg)" \
	&& ok "on --new, the conversation not gone: refused" || bad "on --new, the conversation not gone: refused" "--new again: $(errof on "$idg" --new)"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SG" > "$(tnew "$SG" "$W")"
watch >/dev/null 2>&1; [ "$(jqe ".entries[\"$idg\"].transcript_seen")" = "$SG" ] && ok "the watcher marks a transcript it finds" || bad "the watcher marks a transcript it finds" "seen: $(jqe ".entries[\"$idg\"].transcript_seen")"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli
S = sys.argv[2]; N = "22222222-3333-4444-8555-0000000000ff"
assert not cli.conversation_gone({}) and not cli.conversation_gone({"session_id": N})
assert not cli.conversation_gone({"session_id": N, "transcript_seen": S}) and cli.conversation_gone({"session_id": N, "transcript_seen": N})
assert not cli.conversation_gone({"session_id": S, "transcript_seen": S})' "$REPO" "$SG" \
	&& ok "gone: only the session id seen, with no transcript now (none seen, another id seen, or one there: not)" || bad "gone: only the session id seen, with no transcript now (none seen, another id seen, or one there: not)" "conversation_gone"
echo "== before Claude Code's cleanup: cleanupPeriodDays, the earliest date"
python3 -I - "$REPO" "$T/managed" <<'PY' && ok "cleanupPeriodDays: none set: 30; yours or the managed one (managed-settings.json, managed-settings.d), the largest; one unreadable or that Claude Code refuses (0, a string, 90.5, true, not an object, not JSON): not known" || bad "cleanupPeriodDays: none set: 30; yours or the managed one (managed-settings.json, managed-settings.d), the largest; one unreadable or that Claude Code refuses (0, a string, 90.5, true, not an object, not JSON): not known" "keep_days"
import json, os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli
M, U = sys.argv[2], os.path.expanduser("~/.claude/settings.json")
MS, D = os.path.join(M, "managed-settings.json"), os.path.join(M, "managed-settings.d", "50-x.json")
def put(p, x):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f: f.write(x if isinstance(x, str) else json.dumps(x))
def rm(*ps):
    for p in ps:
        if os.path.exists(p): os.remove(p)
had = open(U).read() if os.path.exists(U) else None
try:
    rm(U, MS, D)
    assert cli.keep_days() == (30, "the default")
    put(U, {"theme": "dark"}); assert cli.keep_days() == (30, "the default")
    put(U, {"cleanupPeriodDays": 90}); assert cli.keep_days() == (90, "your settings")
    put(MS, {"cleanupPeriodDays": 120}); assert cli.keep_days() == (120, "managed settings")
    put(MS, {"cleanupPeriodDays": 60}); assert cli.keep_days() == (90, "your settings")
    put(D, {"cleanupPeriodDays": 200}); assert cli.keep_days() == (200, "managed settings")
    rm(D, MS)
    for x in ({"cleanupPeriodDays": 0}, {"cleanupPeriodDays": "90"}, {"cleanupPeriodDays": 90.5}, {"cleanupPeriodDays": True}, [1], "{not json"):
        put(U, x); assert cli.keep_days() is None, x
    put(U, {"cleanupPeriodDays": 90}); put(D, "{not json"); assert cli.keep_days() is None
finally:
    rm(D, MS)
    if had is None: rm(U)
    else: put(U, had)
PY
tg=$(tfile "$SG"); touch -d '85 days ago' "$tg"
python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry
e = registry.find(registry.load(), sys.argv[2]); m = int(os.stat(sys.argv[3]).st_mtime)
assert cli.delete_from(e, (90, "x")) == m + 90 * 86400 and cli.delete_from(e, None) is None
assert cli.delete_from(dict(e, session_id="22222222-3333-4444-8555-0000000000ff"), (90, "x")) is None' "$REPO" "$idg" "$tg" \
	&& ok "the earliest deletion: its transcript's last write + the period; none with no transcript, or no period known" || bad "the earliest deletion: its transcript's last write + the period; none with no transcript, or no period known" "delete_from"
mkdir -p "$HOME/.claude"; echo '{"cleanupPeriodDays": 90}' > "$HOME/.claude/settings.json"
at=$(date -d "@$(( $(stat -c %Y "$tg") + 90 * 86400 ))" '+%-d %b')
l85=$(asctl list | grep "^$idg "); touch -d '80 days ago' "$tg"; l80=$(asctl list | grep "^$idg ")
seen -F "off (Claude Code can delete its conversation from $at)" <<<"$l85" && ! seen 'can delete' <<<"$l80" \
	&& ok "list: from 7 days before, the date Claude Code can delete its conversation; not before" || bad "list: from 7 days before, the date Claude Code can delete its conversation; not before" "list: $l85 / $l80"
rm -f "$HOME/.claude/settings.json"
asctl forget "$idg" >/dev/null
}

# asctl retention: Claude Code's cleanupPeriodDays said, and set in the user's settings.json only
# (asc/cli.py write_keep). In a home of its own ($H9): its conversations and favorites only.
case_retention() {
H9="$T/h9"; U="$T/h9/.claude/settings.json"; MS="$T/managed/managed-settings.json"; P9="$T/h9/.claude/projects"
mkdir -p "$P9/-w" "$P9/-v" "$T/managed"; rm -f "$MS"
R() { HOME="$H9" "$REPO/bin/asctl" retention "$@" </dev/null 2>&1; }
fp() { if [ -e "$1" ] || [ -L "$1" ]; then stat -c '%i %Y %a %F' "$1"; md5sum < "$1"; else echo none; fi; }
py9() { HOME="$H9" python3 -I - "$REPO" "$@"; }
echo "== retention: Claude Code's cleanupPeriodDays"
o1=$(R); printf '{"cleanupPeriodDays": 90}' > "$U"; o2=$(R)
echo '{"cleanupPeriodDays": 365}' > "$MS"; o3=$(R); rm "$U"; o4=$(R); rm -f "$MS"
seen -F "keep conversations: 30 days (the default). Claude Code deletes a conversation not used for this long" <<<"$o1" \
	&& seen -Fx "keep conversations: 90 days (your settings). Claude Code deletes a conversation not used for this long, and its other old files." <<<"$o2" \
	&& seen -F "keep conversations: 365 days (managed settings); your settings say 90, which applies only when longer." <<<"$o3" \
	&& seen -Fx "keep conversations: 365 days (managed settings). Claude Code deletes a conversation not used for this long, and its other old files." <<<"$o4" \
	&& ok "retention: the period and where from (the default, yours, managed settings longer: yours said when set)" || bad "retention: the period and where from (the default, yours, managed settings longer: yours said when set)" "$o1 / $o2 / $o3 / $o4"
printf '{\n  "theme": "dark",\n  "zz": [1, {"a": "\xc3\xa9"}],\n  "cleanupPeriodDays": 90,\n  "b": true\n}\n' > "$U"; chmod 640 "$U"; cp "$U" "$T/u0"
printf '{\n  "theme": "dark",\n  "zz": [\n    1,\n    {\n      "a": "\xc3\xa9"\n    }\n  ],\n  "cleanupPeriodDays": 120,\n  "b": true\n}\n' > "$T/u1"
o=$(R 120)
cmp -s "$U" "$T/u1" && [ "$(stat -c %a "$U")" = 640 ] && cmp -s "$U.asctl-backup" "$T/u0" && [ "$(stat -c %a "$U.asctl-backup")" = 600 ] \
	&& seen -Fx "keep conversations: 120 days (your settings). Claude Code deletes a conversation not used for this long, and its other old files. Your settings had 90; the file before is kept as ~/.claude/settings.json.asctl-backup." <<<"$o" \
	&& ok "retention DAYS: that key only, the others kept in order, written as Claude Code does (2-space JSON); its mode kept; the file before kept as settings.json.asctl-backup (0600)" || bad "retention DAYS: that key only, the others kept in order, written as Claude Code does (2-space JSON); its mode kept; the file before kept as settings.json.asctl-backup (0600)" "$o / $(cat "$U")"
printf '{\n  "theme": "dark",\n  "zz": [\n    1,\n    {\n      "a": "\xc3\xa9"\n    }\n  ],\n  "b": true\n}\n' > "$T/u3"
o=$(R default --yes); f1="$(fp "$U") $(fp "$U.asctl-backup")"; o2=$(R default); f2="$(fp "$U") $(fp "$U.asctl-backup")"
cmp -s "$U" "$T/u3" && f3=ok || f3="not as expected: $(cat "$U")"
printf '{"a": 1, "cleanupPeriodDays": 40}' > "$U"; R 50 >/dev/null
printf '{\n  "a": 1,\n  "cleanupPeriodDays": 50\n}' > "$T/u2"
[ "$f3" = ok ] && seen -F "keep conversations: 30 days (the default)." <<<"$o" && seen -F "Your settings had 120;" <<<"$o" \
	&& seen -Fx "keep conversations: your settings already have none; nothing changed" <<<"$o2" && [ "$f1" = "$f2" ] && cmp -s "$U" "$T/u2" \
	&& ok "retention default: the key removed; already so: nothing written; a file without a last newline stays so" || bad "retention default: the key removed; already so: nothing written; a file without a last newline stays so" "$f3 / $o / $o2 / $f1 / $f2 / $(od -c "$U" | tail -3)"
f0="$(fp "$U") $(fp "$U.asctl-backup")"; why=""
for v in 0 36501 100000 abc 1e3 "" -- -5; do
	[ "$v" = -- ] && continue
	o=$(R -- "$v") && why="$why $v: exit 0"
	[ "$v" = -5 ] || seen -Fx "asctl: retention: a number of days from 1 to 36500, or default" <<<"$o" || why="$why $v: $o"
done
[ -z "$why" ] && [ "$f0" = "$(fp "$U") $(fp "$U.asctl-backup")" ] \
	&& ok "retention: 0, over 36500, a word, -5: refused, nothing written" || bad "retention: 0, over 36500, a word, -5: refused, nothing written" "$why"
mkdir -p "$H9/dot"; mv "$U" "$H9/dot/cs.json"; ln -s ../dot/cs.json "$U"; rm -f "$U.asctl-backup"
o=$(R 200)
[ -L "$U" ] && [ "$(readlink "$U")" = ../dot/cs.json ] && [ "$(jq .cleanupPeriodDays "$H9/dot/cs.json")" = 200 ] \
	&& [ "$(jq .cleanupPeriodDays "$H9/dot/cs.json.asctl-backup")" = 50 ] && [ ! -e "$U.asctl-backup" ] && sl=ok || sl="$o / $(ls -l "$H9/.claude" "$H9/dot")"
rm "$U"; ln -s ../dot/none.json "$U"; o=$(R 200)
[ "$sl" = ok ] && seen -Fx "asctl: ~/.claude/settings.json is a symlink to nothing: fix it by hand" <<<"$o" && [ ! -e "$H9/dot/none.json" ] \
	&& ok "retention: a symlinked settings.json: its target written (its backup beside it), the link kept; a link to nothing: refused" || bad "retention: a symlinked settings.json: its target written (its backup beside it), the link kept; a link to nothing: refused" "$sl / $o"
rm -f "$U" "$U.asctl-backup"; why=""
for x in '{not json' '{"a": 1, "a": 2}' '{"a": NaN}' '[1]' '{"cleanupPeriodDays": 0}' '{"cleanupPeriodDays": "90"}'; do
	printf '%s' "$x" > "$U"; f0=$(fp "$U")
	o=$(R 100 --yes) && why="$why [$x]: exit 0"
	[ "$f0" = "$(fp "$U")" ] && [ ! -e "$U.asctl-backup" ] || why="$why [$x]: written"
	seen -E "^asctl: (Claude Code's settings \(yours or the managed ones\) cannot be read, or hold a cleanupPeriodDays it refuses: its cleanup is paused until they are fixed by hand; nothing changed|~/.claude/settings.json does not read as JSON \(the key 'a' is there twice\): fix it by hand)$" <<<"$o" || why="$why [$x]: $o"
done
rm -f "$U"; mkdir "$U"; o=$(R 100); rmdir "$U"; mkfifo "$U"; o2=$(timeout 10 bash -c 'HOME="$1" "$2/bin/asctl" retention </dev/null 2>&1' _ "$H9" "$REPO"); rm "$U"
seen -Fx "asctl: Claude Code's settings (yours or the managed ones) cannot be read, or hold a cleanupPeriodDays it refuses: its cleanup is paused until they are fixed by hand; nothing changed" <<<"$o" || why="$why [a folder]: $o"
seen -Fx "asctl: Claude Code's settings (yours or the managed ones) cannot be read, or hold a cleanupPeriodDays it refuses: its cleanup is paused until they are fixed by hand" <<<"$o2" || why="$why [a fifo]: $o2"
mkdir "$U"; e=$(py9 <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); from asc import cli
try:
    cli.write_keep(100)
except cli.RegistryError as x:
    print(x)
PY
); rmdir "$U"
[ "$e" = "~/.claude/settings.json is not a file of your own: fix it by hand" ] || why="$why [write_keep, a folder]: $e"
printf '{"cleanupPeriodDays": 90}\n' > "$U"; f0=$(fp "$U"); chmod 500 "$H9/.claude"; o=$(R 100); chmod 700 "$H9/.claude"
seen -Fx "asctl: ~/.claude/settings.json could not be written (Permission denied): nothing changed" <<<"$o" && [ "$f0" = "$(fp "$U")" ] && [ ! -e "$U.asctl-backup" ] || why="$why [a folder not writable]: $o"
rm -f "$U"
[ -z "$why" ] && ok "retention: refused, nothing written: not JSON, a key twice, NaN, not an object, a value Claude Code refuses, a folder, a folder it cannot write in; a FIFO not waited on" || bad "retention: refused, nothing written: not JSON, a key twice, NaN, not an object, a value Claude Code refuses, a folder, a folder it cannot write in; a FIFO not waited on" "$why"
o=$(R 100); f=$(printf '{\n  "cleanupPeriodDays": 100\n}\n' | cmp -s - "$U" && stat -c %a "$U")
mv "$H9/.claude" "$H9/claude-aside"; o2=$(R 100); mv "$H9/claude-aside" "$H9/.claude"
[ "$f" = 600 ] && [ ! -e "$U.asctl-backup" ] && seen -F "Your settings had none." <<<"$o" && ! seen "kept as" <<<"$o" \
	&& seen -Fx "asctl: there is no ~/.claude: Claude Code has not run as you" <<<"$o2" \
	&& ok "retention: no settings.json yet: made (0600), no backup; no ~/.claude: refused" || bad "retention: no settings.json yet: made (0600), no backup; no ~/.claude: refused" "$f / $o / $o2"
echo "== retention: lowering says what Claude Code's next cleanup deletes, and asks"
A9=22222222-3333-4444-8555-00000000a901 B9=22222222-3333-4444-8555-00000000a902 C9=22222222-3333-4444-8555-00000000a903
D9=22222222-3333-4444-8555-00000000a904 E9=22222222-3333-4444-8555-00000000a905
for s in $A9 $B9 $C9 $D9 $E9; do echo '{}' > "$P9/-w/$s.jsonl"; done; echo '{}' > "$P9/-w/notes.jsonl"; echo '{}' > "$P9/-v/$A9.jsonl"
touch -d '50 days ago' "$P9/-w/$A9.jsonl" "$P9/-w/$B9.jsonl" "$P9/-w/$E9.jsonl" "$P9/-w/notes.jsonl"; touch -d '70 days ago' "$P9/-w/$C9.jsonl"
py9 "$A9" "$B9" "$C9" <<'PY' || stop "favorites in a home of the case's own"
import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d:
    for i, (n, s) in enumerate(zip(("ay", "bee", "cee"), sys.argv[2:])):
        d["entries"][f"990{i + 1}"] = {"id4": f"990{i + 1}", "name": n, "tmux": f"{n}-990{i + 1}", "session_id": s, "cwd": "/w"}
PY
printf '{"cleanupPeriodDays": 90}\n' > "$U"; f0=$(fp "$U"); rm -f "$U.asctl-backup"
o=$(R 40); x=$?
[ "$x" = 1 ] && seen -Fx "asctl: Claude Code's next cleanup (about once a day) deletes 3 conversations not used in 40 days, 2 of them favorites: bee-9902, cee-9903. They can't be brought back. Its other old files go too. Nothing changed: asctl retention 40 --yes sets it" <<<"$o" \
	&& [ "$f0" = "$(fp "$U")" ] && [ ! -e "$U.asctl-backup" ] \
	&& ok "retention, lower, no terminal: refused, saying how many conversations go and which favorites (by the newest copy of each; a session id's file only); nothing written" || bad "retention, lower, no terminal: refused, saying how many conversations go and which favorites (by the newest copy of each; a session id's file only); nothing written" "$x: $o"
o1=$(R 40 --dry-run); o2=$(R 60 --dry-run); o3=$(R 80 --dry-run); o4=$(R 120 --dry-run)
seen -Fx "Claude Code's next cleanup (about once a day) deletes 3 conversations not used in 40 days, 2 of them favorites: bee-9902, cee-9903. They can't be brought back. Its other old files go too." <<<"$o1" \
	&& seen -Fx "Claude Code's next cleanup (about once a day) deletes 1 conversation not used in 60 days, 1 of them a favorite: cee-9903. It can't be brought back. Its other old files go too." <<<"$o2" \
	&& seen -Fx "No conversation is older than 80 days now. From now on Claude Code's cleanup (about once a day) deletes one not used for 80 days, and its other old files too." <<<"$o3" \
	&& seen -Fx "keep conversations: 120 days; nothing is deleted sooner" <<<"$o4" && [ "$f0" = "$(fp "$U")" ] && [ ! -e "$U.asctl-backup" ] \
	&& ok "retention --dry-run: what lowering deletes (none now: said); raising: nothing sooner; nothing written" || bad "retention --dry-run: what lowering deletes (none now: said); raising: nothing sooner; nothing written" "$o1 / $o2 / $o3 / $o4"
o=$(R 40 --yes); ev=$(tail -1 "$H9/.local/state/agent-session-control/events.jsonl" 2>/dev/null)
[ "$(jq .cleanupPeriodDays "$U")" = 40 ] && seen -F "keep conversations: 40 days (your settings)." <<<"$o" \
	&& [ "$(jq -r '[.kind, .by, .text] | join("|")' <<<"$ev")" = "setting|cli|keep conversations: 40 in your settings (was 90)" ] \
	&& ok "retention --yes: lowered; a setting event" || bad "retention --yes: lowered; a setting event" "$o / $ev"
tty9=$(py9 <<'PY'
import os, pty, subprocess, sys
def run(answer):
    m, s = pty.openpty()
    p = subprocess.Popen([os.path.join(sys.argv[1], "bin", "asctl"), "retention", "20"], stdin=s, stdout=s, stderr=s, close_fds=True)
    os.close(s); out = b""
    while b"[y/N] " not in out:
        try:
            b = os.read(m, 4096)
        except OSError:
            break
        if not b:
            break
        out += b
    os.write(m, answer + b"\n")
    while True:
        try:
            b = os.read(m, 4096)
        except OSError:
            break
        if not b:
            break
        out += b
    os.close(m)
    return p.wait(timeout=30), out.decode().replace("\r", "")
a, b = run(b"n"), run(b"y")
print(repr((a, b)))
PY
)
[ "$(jq .cleanupPeriodDays "$U")" = 20 ] && seen -F "(1, \"Claude Code's next cleanup (about once a day) deletes 3 conversations not used in 20 days, 2 of them favorites: bee-9902, cee-9903. They can't be brought back. Its other old files go too.\\nKeep conversations 20 days? [y/N] n\\nnothing changed\\n\")" <<<"$tty9" \
	&& seen -F "(0, \"Claude Code's next cleanup" <<<"$tty9" && seen -F "y\\nkeep conversations: 20 days (your settings)." <<<"$tty9" \
	&& ok "retention, lower, on a terminal: says what goes and asks: n: nothing changed (exit 1); y: set" || bad "retention, lower, on a terminal: says what goes and asks: n: nothing changed (exit 1); y: set" "$tty9"
echo '{"cleanupPeriodDays": 365}' > "$MS"; o=$(R 10); o2=$(R 10 --dry-run); rm -f "$MS"
[ "$(jq .cleanupPeriodDays "$U")" = 10 ] && seen -F "keep conversations: 365 days (managed settings); your settings say 10, which applies only when longer." <<<"$o" \
	&& seen -Fx "keep conversations: 365 days; nothing is deleted sooner" <<<"$o2" \
	&& ok "retention: managed settings longer: lowering yours does not ask (the period that applies stays)" || bad "retention: managed settings longer: lowering yours does not ask (the period that applies stays)" "$o / $o2"
printf '{"cleanupPeriodDays": 90}\n' > "$U"
py9 "$U" <<'PY' && ok "write_keep: the file changed while asctl wrote it (other bytes, or the same ones in a new file): refused, the other writer's file left as it is, no temp file left" || bad "write_keep: the file changed while asctl wrote it (other bytes, or the same ones in a new file): refused, the other writer's file left as it is, no temp file left" "write_keep"
import glob, os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli
U = sys.argv[2]; real, n = cli._settings_raw, [0]
def raw(p):
    n[0] += 1
    if n[0] == 2:
        with open(p + ".new", "w") as f: f.write(other)
        os.replace(p + ".new", p)
    return real(p)
cli._settings_raw = raw
for other in ('{"other": 1}\n', None):  # None: the same bytes as read, in a new file
    n[0] = 0; other = other or open(U).read()
    try:
        cli.write_keep(30)
    except cli.RegistryError as x:
        assert str(x) == "~/.claude/settings.json changed while asctl wrote it (Claude Code may have saved it): nothing changed; try again", x
    else:
        raise AssertionError("written")
    assert open(U).read() == other and n[0] == 2
    assert sorted(os.listdir(os.path.dirname(U))) == ["projects", "settings.json", "settings.json.asctl-backup"], os.listdir(os.path.dirname(U))
PY
printf '{"cleanupPeriodDays": 90}\n' > "$U"; f0=$(fp "$U")
SD9="$H9/.local/state/agent-session-control"; rm -f "$SD9/held" "$SD9/go"
py9 "$SD9" <<'PY' &
import fcntl, os, sys, time
sys.path.insert(0, sys.argv[1]); from asc import registry
fd = os.open(os.path.join(registry.state_dir(), "claude-settings.lock"), os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX); open(os.path.join(sys.argv[2], "held"), "w").close()
end = time.monotonic() + 30
while not os.path.exists(os.path.join(sys.argv[2], "go")) and time.monotonic() < end:
    time.sleep(0.05)
PY
hold=$!; poll 10 test -e "$SD9/held" || stop "the settings lock held by another process"
HOME="$H9" "$REPO/bin/asctl" retention 100 </dev/null >"$T/r9.out" 2>&1 & a9=$!
# blocked on the lock: the kernel says so (its wait channel, or /proc/locks' waiter line)
waits9() { grep -q lock "/proc/$a9/wchan" 2>/dev/null || grep -Eq -- "-> FLOCK +ADVISORY +WRITE +$a9 " /proc/locks; }
# shellcheck disable=SC2329  # called by poll
ended_or_waits9() { ! kill -0 "$a9" 2>/dev/null || waits9; }
poll 10 ended_or_waits9 || stop "asctl retention neither ended nor waited on the lock in 10 s"
w=$(waits9 && echo waits); f1=$(fp "$U"); touch "$SD9/go"; wait "$a9"; x=$?; wait "$hold"; rm -f "$SD9/held" "$SD9/go"
[ "$w" = waits ] && [ "$f0" = "$f1" ] && [ "$x" = 0 ] && [ "$(jq .cleanupPeriodDays "$U")" = 100 ] \
	&& ok "write_keep: one at a time (another asctl retention holding the lock: waited for)" || bad "write_keep: one at a time (another asctl retention holding the lock: waited for)" "$w / exit $x / $(cat "$T/r9.out")"
py9 "$T/managed" <<'PY' && ok "keep_parts: yours, and the largest managed one; NaN refused as Claude Code does; the period that applies (keep_of)" || bad "keep_parts: yours, and the largest managed one; NaN refused as Claude Code does; the period that applies (keep_of)" "keep_parts"
import json, os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli
M, U = sys.argv[2], os.path.expanduser("~/.claude/settings.json")
MS, D = os.path.join(M, "managed-settings.json"), os.path.join(M, "managed-settings.d", "50-x.json")
def put(p, x):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f: f.write(x if isinstance(x, str) else json.dumps(x))
try:
    put(U, {"cleanupPeriodDays": 90}); assert cli.keep_parts() == {"yours": 90, "managed": None}
    put(MS, {"cleanupPeriodDays": 60}); put(D, {"cleanupPeriodDays": 45}); assert cli.keep_parts() == {"yours": 90, "managed": 60}
    put(D, {"cleanupPeriodDays": 400}); assert cli.keep_parts() == {"yours": 90, "managed": 400}
    put(U, {}); assert cli.keep_parts() == {"yours": None, "managed": 400}
    os.remove(MS); os.remove(D); assert cli.keep_parts() == {"yours": None, "managed": None}
    put(U, '{"x": NaN}'); assert cli.keep_parts() is None
    put(U, "[" * 100000 + "]" * 100000); assert cli.keep_parts() is None
    put(U, {"cleanupPeriodDays": 90}); assert cli.keep_days({"yours": 5, "managed": None}) == (5, "your settings") and cli.keep_days(None) is None
    assert cli.keep_of(None, None) == 30 and cli.keep_of(10, None) == 10 and cli.keep_of(None, 7) == 7 and cli.keep_of(10, 20) == 20 and cli.keep_of(20, 10) == 20
finally:
    for p in (MS, D):
        if os.path.exists(p): os.remove(p)
PY
py9 "$U" <<'PY' && ok "write_keep refuses, nothing written: unreadable, over 1 MB, not your own, NaN, not an object, nested too deep; a file over 64 KB read whole; lower_said: five favorites named, then how many more" || bad "write_keep refuses, nothing written: unreadable, over 1 MB, not your own, NaN, not an object, nested too deep; a file over 64 KB read whole; lower_said: five favorites named, then how many more" "write_keep"
import json, os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli
U = sys.argv[2]
def refused(text, why, mode=0o600, start=False):
    with open(U, "w") as f: f.write(text)
    os.chmod(U, mode); before = (os.stat(U).st_ino, os.stat(U).st_mtime_ns)
    try:
        cli.write_keep(10)
    except cli.RegistryError as x:
        assert (str(x).startswith(why) and str(x).endswith("): fix it by hand")) if start else str(x) == why, (str(x), why)
    else:
        raise AssertionError(("written", why))
    finally:
        os.chmod(U, 0o600)
    assert (os.stat(U).st_ino, os.stat(U).st_mtime_ns) == before and not os.path.exists(U + ".asctl-backup"), why
if os.path.exists(U + ".asctl-backup"): os.remove(U + ".asctl-backup")
refused("{}", "~/.claude/settings.json cannot be read: Permission denied", 0)
refused('{"x": "' + "y" * (1 << 20) + '"}', "~/.claude/settings.json is over 1 MB: fix it by hand")
refused('{"a": NaN}', "~/.claude/settings.json does not read as JSON (NaN is not JSON): fix it by hand")
refused("[1]", "~/.claude/settings.json is not a JSON object: fix it by hand")
refused("[" * 100000 + "]" * 100000, "~/.claude/settings.json does not read as JSON (maximum recursion depth exceeded", start=True)
uid = os.getuid; cli.os.getuid = lambda: uid() + 1
try:
    refused("{}", "~/.claude/settings.json is not a file of your own: fix it by hand")
finally:
    cli.os.getuid = uid
with open(U, "w") as f: json.dump({"big": "z" * 100000, "cleanupPeriodDays": 9}, f)
cli.write_keep(10); d = json.load(open(U)); assert d == {"big": "z" * 100000, "cleanupPeriodDays": 10}, len(open(U).read())
cli.old_conversations = lambda days: (9, ["a", "b", "c", "d", "e", "f", "g"])
assert cli.lower_said(10) == ("Claude Code's next cleanup (about once a day) deletes 9 conversations not used in 10 days, 7 of them favorites: "
                              "a, b, c, d, e and 2 more. They can't be brought back. Its other old files go too."), cli.lower_said(10)
PY
}

# asctl new: a new favorite in a folder pasted by path, started as new (no transcript yet); its
# folder's checks. Claude Code's trust prompt: a start leaves its claude waiting at it (never
# answered by asctl itself), asctl trust answers it, Off closes it.
case_launcher() {
server_up
echo "== a favorite's launcher: run in claude's place, with claude's arguments, checked at every start"
L="$HOME/lbin"; LP="$HOME/lproj"; LOG="$HOME/launcher.log"
mkdir -p "$L" "$LP"; printf '%s\n' "$LP" >> "$HOME/fake-trusted"
# a launcher as a user writes one: what it was given, logged, then exec claude (the fake one here)
printf '%s\n' '#!/usr/bin/env bash' 'echo "launcher pid=$$ cwd=$PWD args=$*" >> "$HOME/launcher.log"' 'exec "$ASC_CLAUDE" "$@"' > "$L/claude-work"
chmod 700 "$L/claude-work"
python3 -I - "$REPO" <<'PY' && ok "launcher_why: a file of yours, executable, writable by no one else, in folders of yours (hidden ones too; the group only your own), a link's folder and target too, not named claude, an absolute path" || bad "launcher_why: a file of yours, executable, writable by no one else, in folders of yours (hidden ones too; the group only your own), a link's folder and target too, not named claude, an absolute path" "see above"
import os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli, registry
H = os.path.realpath(os.path.expanduser("~")); L = H + "/lbin"; w = cli.launcher_why
def f(p, mode=0o700):
    with open(p, "w") as x:
        x.write("#!/bin/sh\n")
    os.chmod(p, mode)
    return p
good = L + "/claude-work"
assert w(good) == "", w(good)
assert w(f(L + "/gw", 0o770)) == "others can write to it", w(L + "/gw")
assert w(f(L + "/ow", 0o702)) == "others can write to it", w(L + "/ow")
assert w(f(L + "/nx", 0o600)) == "it is not executable (chmod u+x)", w(L + "/nx")
assert w(L + "/none") == "it does not exist", w(L + "/none")
os.makedirs(L + "/adir", exist_ok=True)
assert w(L + "/adir") == "it is not a file", w(L + "/adir")
os.makedirs(H + "/.hid", exist_ok=True)
assert w(f(H + "/.hid/run")) == "", w(H + "/.hid/run")  # a hidden folder: as any other (~/.local/bin)
os.makedirs(H + "/lopen", exist_ok=True); f(H + "/lopen/run"); os.chmod(H + "/lopen", 0o777)
assert w(H + "/lopen/run") == H + "/lopen is not yours, or others can write to it", w(H + "/lopen/run")
os.symlink(H + "/lopen/run", L + "/to-open"); os.symlink(good, H + "/lopen/link")
assert w(L + "/to-open") == H + "/lopen is not yours, or others can write to it", w(L + "/to-open")  # its target's folder
assert w(H + "/lopen/link") == H + "/lopen is not yours, or others can write to it", w(H + "/lopen/link")  # the link's own folder
os.chmod(H + "/lopen", 0o770)
assert w(H + "/lopen/run") == "", w(H + "/lopen/run")  # writable by the group, the group your own
os.chmod(H, 0o757)
assert w(good) == H + " is not yours, or others can write to it", w(good)  # the home itself
os.chmod(H, 0o755)
assert "is not in your home folder" in w("/bin/sh"), w("/bin/sh")
os.symlink("/bin/sh", L + "/out")
assert "is not in your home folder" in w(L + "/out"), w(L + "/out")  # a link out of the home
os.symlink(good, L + "/ok-link")
assert w(L + "/ok-link") == "", w(L + "/ok-link")
named = "it is named claude (asctl would take it for a claude while it runs): give it another name"
assert w(f(L + "/claude")) == named, w(L + "/claude")
os.symlink(L + "/claude", L + "/runs")
assert w(L + "/runs") == named, w(L + "/runs")  # its target named so
assert w("lbin/claude-work") == "not an absolute path (or ~/...)", w("lbin/claude-work")
pathmsg = "a path of 1 to 4096 characters, none a control or format character, is needed"
assert w(L + "/a\x07b") == pathmsg and w("") == pathmsg, w(L + "/a\x07b")
assert w(good + "/x") == good + " is not a folder", w(good + "/x")  # a path through a file
f(L + "/t\x07")
os.symlink(L + "/t\x07", L + "/ctl")
assert w(L + "/ctl") == pathmsg, w(L + "/ctl")  # its target's name
os.symlink(good, H + "/.hid/claude")
assert w(H + "/.hid/claude") == named, w(H + "/.hid/claude")  # a link named so
real, gid = os.lstat, os.getgid()
def other(p, *a, **k):  # the same file or folder, another user's
    st = real(p, *a, **k)
    return os.stat_result(tuple(st[:4]) + (st.st_uid + 1,) + tuple(st[5:10])) if p in theirs else st
os.lstat = other
theirs = {good}
assert w(good) == "it is not yours", w(good)
theirs = {L}
assert w(good) == L + " is not yours, or others can write to it", w(good)
os.lstat = real
os.chmod(L, 0o770); os.getgid = lambda: gid + 1  # writable by a group not your own
assert w(good) == L + " is not yours, or others can write to it", w(good)
os.getgid = lambda: gid; os.chmod(L, 0o700)
assert cli.entry_launcher_why({"id4": "0001"}) == "" and cli.entry_launcher_why({"launcher": 5}) == "not a path"
assert cli.launcher_refused({"id4": "0001", "launcher": 5}) == "launcher 5: not a path; nothing was started (asctl launcher 0001 - clears it)"
assert cli.launcher_refused({"id4": "0001", "launcher": good}) == "" and cli.launcher_refused({"id4": "0001"}) == ""
assert cli.launcher_arg("~/lbin/ok-link") == os.path.expanduser("~/lbin/ok-link")  # as given: a link stays a link
try:
    cli.launcher_arg("~/lbin/gw")
    raise AssertionError("launcher_arg took a file others can write to")
except registry.RegistryError as x:
    assert str(x) == "launcher ~/lbin/gw: others can write to it", str(x)
PY
asctl new "$LP" --name lnw --launcher '~/lbin/claude-work' >/dev/null; idl=$(jq -r --arg c "$LP" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG")
p1=$(claude_now "lnw-$idl")
# the launcher's own pid is claude's (exec), and it got claude's arguments exactly, in its folder
[ -n "$idl" ] && [ -n "$p1" ] && [ "$(jqe ".entries[\"$idl\"].launcher")" = "$L/claude-work" ] && [ "$(sed -n 's/^launcher //p' "$LOG" | grep "^pid=$p1 ")" = "$(grep "^pid=$p1 .* args=" "$HOME/claude-args.log")" ] \
	&& sed -n 's/^launcher //p' "$LOG" | seen "^pid=$p1 cwd=$LP args=--session-id [-0-9a-f]* --name lnw-$idl --permission-mode auto --debug=bridge --debug-file " && last new | seen -F "launcher ~/lbin/claude-work" \
	&& ok "new --launcher: stored; its start ran the launcher in its folder with claude's arguments, and its exec is the claude asctl found" || bad "new --launcher: stored; its start ran the launcher in its folder with claude's arguments, and its exec is the claude asctl found" "id $idl pid $p1 / $(cat "$LOG") / $(grep -F "pid=$p1 " "$HOME/claude-args.log")"
asctl list | seen -F "  launcher=~/lbin/claude-work" && ok "list: launcher= at the end of its line" || bad "list: launcher= at the end of its line" "list: $(asctl list)"
o=$(errof launcher "$idl" -)
seen -F "lnw-$idl is on: its launcher changes only while it is off" <<<"$o" && [ "$(jqe ".entries[\"$idl\"].launcher")" = "$L/claude-work" ] \
	&& ok "launcher: refused while it is not off, nothing changed" || bad "launcher: refused while it is not off, nothing changed" "launcher while on: $o"
asctl off "$idl" >/dev/null
o=$(errof launcher "$idl" "$L/gw")
seen -F "launcher $L/gw: others can write to it" <<<"$o" && [ "$(jqe ".entries[\"$idl\"].launcher")" = "$L/claude-work" ] && last refused | seen -F "launcher: launcher $L/gw: others can write to it" \
	&& ok "launcher: a file that fails the check refused (logged), nothing changed" || bad "launcher: a file that fails the check refused (logged), nothing changed" "launcher gw: $o"
asctl launcher "$idl" - >/dev/null; e0=$(evn launcher); o=$(asctl launcher "$idl" -)
[ "$(jqe ".entries[\"$idl\"] | has(\"launcher\")")" = false ] && last launcher | seen -F "lnw-$idl: launcher none (was ~/lbin/claude-work)" && [ "$(evn launcher)" = "$e0" ] && seen -F "launcher none already; nothing changed" <<<"$o" \
	&& ok "launcher -: cleared and logged; again: nothing changed, not logged" || bad "launcher -: cleared and logged; again: nothing changed, not logged" "clear: $(jqe ".entries[\"$idl\"]") / $o"
n0=$(wc -l < "$LOG"); asctl on "$idl" >/dev/null; p0=$(claude_now "lnw-$idl")
[ -n "$p0" ] && [ "$(wc -l < "$LOG")" = "$n0" ] && grep "^pid=$p0 .* args=" "$HOME/claude-args.log" | seen -- "--name lnw-$idl " && ! asctl list | seen -F "launcher=" \
	&& ok "on with no launcher: claude itself, as before" || bad "on with no launcher: claude itself, as before" "on: $p0 / $(tail -1 "$LOG")"
asctl off "$idl" >/dev/null
asctl launcher "$idl" '~/lbin/ok-link' >/dev/null
[ "$(jqe ".entries[\"$idl\"].launcher")" = "$L/ok-link" ] && last launcher | seen -F "lnw-$idl: launcher ~/lbin/ok-link (was none)" \
	&& ok "launcher: set (~/ taken), a link kept as given, logged" || bad "launcher: set (~/ taken), a link kept as given, logged" "set: $(jqe ".entries[\"$idl\"]")"
chmod o+w "$L/claude-work"; n0=$(wc -l < "$HOME/claude-args.log")
o=$(errof on "$idl")
want="launcher ~/lbin/ok-link: others can write to it; nothing was started (asctl launcher $idl - clears it)"
seen -xF "asctl: $want" <<<"$o" && ! tm has-session -t "=lnw-$idl" 2>/dev/null && [ "$(wc -l < "$HOME/claude-args.log")" = "$n0" ] && last refused | seen -F "on: $want" \
	&& ok "on: its launcher (a link's target) fails the check: refused and logged, nothing started, never claude itself" || bad "on: its launcher (a link's target) fails the check: refused and logged, nothing started, never claude itself" "on: $o"
asctl list | seen -F "  launcher=~/lbin/ok-link (can't be used: others can write to it)" && ok "list: a launcher that can't be used says why" || bad "list: a launcher that can't be used says why" "list: $(asctl list)"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import boot, registry
boot._start(registry.find(registry.load(), sys.argv[2]), [])' "$REPO" "$idl"
last refused | seen -F "boot: $want" && ! tm has-session -t "=lnw-$idl" 2>/dev/null && ok "boot (resurrect): refused for its launcher, logged" || bad "boot (resurrect): refused for its launcher, logged" "boot: $(last refused)"
chmod o-w "$L/claude-work"
asctl on "$idl" >/dev/null; p2=$(claude_now "lnw-$idl")
[ -n "$p2" ] && [ "$(sed -n 's/^launcher //p' "$LOG" | grep "^pid=$p2 ")" = "$(grep "^pid=$p2 .* args=" "$HOME/claude-args.log")" ] && ok "on: through its launcher (a link), with claude's arguments" || bad "on: through its launcher (a link), with claude's arguments" "on: $p2 / $(tail -2 "$LOG")"
chmod o+w "$L/claude-work"
o=$(errof restart "$idl")
seen -xF "asctl: $want" <<<"$o" && [ "$(claude_now "lnw-$idl")" = "$p2" ] && ok "restart: its launcher fails the check: refused before anything is ended" || bad "restart: its launcher fails the check: refused before anything is ended" "restart: $o"
chmod o-w "$L/claude-work"
asctl restart "$idl" >/dev/null; p3=$(claude_now "lnw-$idl")
[ -n "$p3" ] && [ "$p3" != "$p2" ] && [ "$(sed -n 's/^launcher //p' "$LOG" | grep "^pid=$p3 ")" = "$(grep "^pid=$p3 .* args=" "$HOME/claude-args.log")" ] && ok "restart: through its launcher" || bad "restart: through its launcher" "restart: $p2 $p3 / $(tail -2 "$LOG")"
pane=$(tm list-panes -t "=lnw-$idl:" -F '#{pane_id}')
kill -INT "$p3"
# shellcheck disable=SC2329  # called by poll
lended() { asctl list | seen -E "^$idl  lnw-$idl +tmux up, claude ended \(0\)"; }
poll 5 lended || stop "its claude from its launcher ended with exit 0, its tmux session up"
chmod o+w "$L/claude-work"
why=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry, watch
e = registry.find(registry.load(), sys.argv[2])
with registry.entry_lock(e["id4"]):
    print(watch._restart(e, cli.started_exit(e), "a test", {"restarted": False}))' "$REPO" "$idl")
[ "$why" = "$want" ] && ! claude_now "lnw-$idl" >/dev/null 2>&1 && ok "the watcher's restart in its pane: refused for its launcher, nothing started" || bad "the watcher's restart in its pane: refused for its launcher, nothing started" "watch: $why"
chmod o-w "$L/claude-work"
asctl restart "$idl" --expect ended >/dev/null; p4=$(claude_now "lnw-$idl")
[ -n "$p4" ] && [ "$(tm list-panes -t "=lnw-$idl:" -F '#{pane_id}')" = "$pane" ] && [ "$(sed -n 's/^launcher //p' "$LOG" | grep "^pid=$p4 ")" = "$(grep "^pid=$p4 .* args=" "$HOME/claude-args.log")" ] \
	&& ok "restart of one that ended: through its launcher, in the same pane" || bad "restart of one that ended: through its launcher, in the same pane" "ended restart: $p4 / $(tail -2 "$LOG")"
asctl off "$idl" >/dev/null
printf '%s\n' '#!/bin/sh' 'exit 3' > "$L/fails"; chmod 700 "$L/fails"; asctl launcher "$idl" "$L/fails" >/dev/null
o=$(errof on "$idl")
seen "^asctl: lnw-$idl: tmux session started, but its launcher or claude exited 3 [0-9]* s after it started" <<<"$o" && ok "on: a launcher that ends before its exec: its launcher or claude named, with its exit code" || bad "on: a launcher that ends before its exec: its launcher or claude named, with its exit code" "on: $o"
asctl off "$idl" >/dev/null
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli
cli._not_up({"id4": "9990", "tmux": "nolaunch-9990", "last_on": 0, "launcher": cli.os.path.expanduser("~/lbin/x")})' "$REPO" 2>&1 \
	| seen -xF 'asctl: nolaunch-9990: tmux session started, but no claude came up (launcher ~/lbin/x must end in exec claude "$@") (see: tmux attach -t =nolaunch-9990)' \
	&& ok "no claude came up from a launcher: said it must end in exec claude" || bad "no claude came up from a launcher: said it must end in exec claude" "not up: see above"
LF=cccccccc-dddd-4eee-8fff-000000000031
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$LP" "$LF" > "$(tnew "$LF" "$LP")"
o=$(errof fav "$LF" --launcher "$L/nx")
seen -F "launcher $L/nx: it is not executable (chmod u+x)" <<<"$o" && ! jq -e --arg s "$LF" 'any(.entries[]; .session_id == $s)' "$REG" >/dev/null \
	&& ok "fav --launcher: checked, a refusal stores nothing" || bad "fav --launcher: checked, a refusal stores nothing" "fav: $o"
asctl fav "$LF" --name lfv --launcher "$L/claude-work" >/dev/null
[ "$(jq -r --arg s "$LF" '.entries[] | select(.session_id == $s) | .launcher' "$REG")" = "$L/claude-work" ] && last fav | seen -F ", launcher ~/lbin/claude-work" \
	&& ok "fav --launcher: stored, said" || bad "fav --launcher: stored, said" "fav: $(jq -c --arg s "$LF" '.entries[] | select(.session_id == $s)' "$REG")"
for x in "$idl" "$(jq -r --arg s "$LF" '.entries[] | select(.session_id == $s) | .id4' "$REG")"; do asctl forget "$x" >/dev/null; done
rm -f "$HOME"/.claude/projects/*/"$LF.jsonl"; chmod 755 "$HOME/lopen"; rm -rf "$L" "$LP" "$HOME/.hid" "$HOME/lopen" "$LOG"
}

case_new_session() {
server_up
echo "== new: a favorite in a folder given by path"
mkdir -p "$HOME/proj" "$HOME/Proj Two" "$HOME/fresh" "$HOME/.hid" "$HOME/open/sub" "$HOME/gw"
chmod o+w "$HOME/open"; chmod g+w "$HOME/gw"; : > "$HOME/nofile"; ln -s "$W" "$HOME/link"
printf '%s\n' "$HOME/proj" "$HOME/Proj Two" >> "$HOME/fake-trusted"
nid() { jq -r --arg c "$1" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG"; }
asctl new "$HOME/proj" --name proj >/dev/null; idn=$(nid "$HOME/proj")
sn=$(jqe ".entries[\"$idn\"].session_id")
[ -n "$idn" ] && lastargs | seen -- "--session-id $sn --name proj-$idn --permission-mode auto" && claude_now "proj-$idn" >/dev/null && last new | seen "new session $idn proj-$idn" \
	&& ok "new: a favorite, its claude up, started as new (--session-id)" || bad "new: a favorite, its claude up, started as new (--session-id)" "new: $idn $(lastargs)"
asctl new '~/Proj Two' --name two --mode manual --rc >/dev/null; id2n=$(nid "$HOME/Proj Two")
[ -n "$id2n" ] && claude_now "two-$id2n" >/dev/null && lastargs | seen -- "--name two-$id2n --permission-mode manual --remote-control two-$id2n" \
	&& ok "new: ~/ taken, its name, its mode and rc" || bad "new: ~/ taken, its name, its mode and rc" "new ~/: $id2n $(lastargs)"
n0=$(jq '.entries | length' "$REG"); s0=$(tm ls -F '#{session_name}' | sort | tr '\n' ' ')
refused() { out=$(errof new --name x "$@"); seen -- "$want" <<<"$out"; }
out=$(errof new "$HOME/proj")
seen 'the following arguments are required: --name' <<<"$out" && ok "new refused: no name (never made up from the folder)" || bad "new refused: no name (never made up from the folder)" "no name: $out"
want="is not an absolute path"; refused proj && ok "new refused: a relative path" || bad "new refused: a relative path" "relative: $out"
want="is not in your home folder"; refused "$W" && ok "new refused: a folder outside the home" || bad "new refused: a folder outside the home" "outside: $out"
want="is not in your home folder"; refused "$HOME/link" && ok "new refused: a link in the home to a folder outside it" || bad "new refused: a link in the home to a folder outside it" "link: $out"
want="not the home folder itself"; refused "$HOME" && ok "new refused: the home folder itself" || bad "new refused: the home folder itself" "home: $out"
want="is a hidden folder, or in one"; refused "$HOME/.hid" && ok "new refused: a hidden folder" || bad "new refused: a hidden folder" "hidden: $out"
want="is not a folder"; refused "$HOME/nofile" && ok "new refused: not a folder" || bad "new refused: not a folder" "not a folder: $out"
want="is not yours, or others can write to it"; refused "$HOME/open" && ok "new refused: a folder others can write to" || bad "new refused: a folder others can write to" "o+w: $out"
want="is not yours, or others can write to it"; refused "$HOME/open/sub" && ok "new refused: in a folder others can write to" || bad "new refused: in a folder others can write to" "in o+w: $out"
want="none a control or format character"; refused "$HOME/pr"$'\t'"oj" && ok "new refused: a control character in the path" || bad "new refused: a control character in the path" "control: $out"
want="none a control or format character"; refused "$HOME/proj"$'\xe2\x80\xae' && ok "new refused: a format character (bidi) in the path" || bad "new refused: a format character (bidi) in the path" "bidi: $out"
# (U+202E right-to-left override, as its UTF-8 bytes: \u needs a UTF-8 locale, the sandbox has none)
mkdir -p "$HOME/b"$'\xe2\x80\xae'"x"; ln -s "$HOME/b"$'\xe2\x80\xae'"x" "$HOME/blink"
want="none a control or format character"; refused "$HOME/blink" && ok "new refused: a link to a folder with a format character in its name" || bad "new refused: a link to a folder with a format character in its name" "bidi link: $out"
# who owns a folder, and its group, as another user would see them (no second user here)
nf() { python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry
u, g = os.getuid(), os.getgid()
os.getuid, os.getgid = (lambda: u + (sys.argv[3] == "uid")), (lambda: g + (sys.argv[3] == "gid"))
try:
    print("taken", cli.new_folder(sys.argv[2]))
except registry.RegistryError as x:
    print(x)' "$REPO" "$1" "${2:-}"; }
nf "$HOME/proj" uid | seen "is not yours" && ok "new refused: a folder not yours" || bad "new refused: a folder not yours" "not yours: $(nf "$HOME/proj" uid)"
nf "$HOME/gw" | seen "^taken $HOME/gw\$" && nf "$HOME/gw" gid | seen "is not yours, or others can write to it" \
	&& ok "new: a folder its own group can write to is taken (umask 002), another group's not" || bad "new: a folder its own group can write to is taken (umask 002), another group's not" "g+w: $(nf "$HOME/gw") / $(nf "$HOME/gw" gid)"
mem 32000000 1600000
want="memory: 5.0% available, a start needs 20% (asctl new --force-memory starts it anyway)"; refused "$HOME/proj" && ok "new refused when memory is short" || bad "new refused when memory is short" "memory: $out"
mem 32000000 16000000
[ "$(jq '.entries | length' "$REG")" = "$n0" ] && [ "$(tm ls -F '#{session_name}' | sort | tr '\n' ' ')" = "$s0" ] \
	&& ok "new refused: no favorite or tmux session left behind" || bad "new refused: no favorite or tmux session left behind" "left: $(jq -c '[.entries[].tmux]' "$REG") / $(tm ls -F '#{session_name}' | tr '\n' ' ')"
echo "== new: a folder Claude Code does not trust yet"
t0=$(date +%s); out=$(asctl new "$HOME/fresh" --name fresh --mode manual); t1=$(date +%s); id3n=$(nid "$HOME/fresh")
[ -n "$id3n" ] && [ $((t1 - t0)) -lt 20 ] && seen "^waiting: fresh-$id3n: its claude waits: Claude Code asks whether to trust $HOME/fresh, not answered" <<<"$out" \
	&& tm has-session -t "=fresh-$id3n" 2>/dev/null && ! claude_now "fresh-$id3n" >/dev/null && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& last untrusted | seen "whether to trust $HOME/fresh, not answered" \
	&& ok "new, an untrusted folder: its claude left at the trust prompt at once, nothing answered, logged" || bad "new, an untrusted folder: its claude left at the trust prompt at once, nothing answered, logged" "new after $((t1 - t0)) s: $id3n $out / $(last untrusted)"
[ "$(jqe ".entries[\"$id3n\"].awaiting_trust | .mode + \" \" + (.rc | tostring)")" = "manual false" ] && asctl list | seen -E "^$id3n  fresh-$id3n +waiting for trust " \
	&& ok "new, an untrusted folder: marked waiting for trust, with its start's mode and rc" || bad "new, an untrusted folder: marked waiting for trust, with its start's mode and rc" "mark: $(jqe ".entries[\"$id3n\"].awaiting_trust") / $(asctl list)"
out=$(errof trust "$idn")
seen "no claude of proj-$idn waits at Claude Code's trust prompt" <<<"$out" && ok "trust refused: a favorite whose claude does not wait at the prompt" || bad "trust refused: a favorite whose claude does not wait at the prompt" "trust of one up: $out"
sp=$(tm split-window -d -P -F '#{pane_id}' -t "=fresh-$id3n:" -- sleep 300)
out=$(errof trust "$id3n"); tm kill-pane -t "$sp"
seen "does not show in 'fresh-$id3n' (its one pane, not in copy mode)" <<<"$out" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: its session not that one pane, nothing answered" || bad "trust refused: its session not that one pane, nothing answered" "trust with two panes: $out"
mk=$(jqe ".entries[\"$id3n\"].awaiting_trust | tojson")
jq --arg i "$id3n" 'del(.entries[$i].awaiting_trust)' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
out=$(errof trust "$id3n")
jq --arg i "$id3n" --argjson m "$mk" '.entries[$i].awaiting_trust = $m' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
seen "no claude of fresh-$id3n waits at Claude Code's trust prompt" <<<"$out" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: a prompt that no start of asctl's left (not marked), nothing answered" || bad "trust refused: a prompt that no start of asctl's left (not marked), nothing answered" "trust unmarked: $out"
# the mark names another pane (a session of the same name made since): not this one's
jq --arg i "$id3n" '.entries[$i].awaiting_trust.pane_pid = 1' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
out=$(errof trust "$id3n"); st=$(asctl list)
jq --arg i "$id3n" --argjson m "$mk" '.entries[$i].awaiting_trust = $m' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
seen "no claude of fresh-$id3n waits" <<<"$out" && ! seen -E "^$id3n  fresh-$id3n +waiting for trust" <<<"$st" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: the mark of another pane (a session of the same name made since), nothing answered" || bad "trust refused: the mark of another pane (a session of the same name made since), nothing answered" "other pane: $out"
# the prompt names another folder, one the favorite's is the start of
mkdir -p "$HOME/fre"
jq --arg i "$id3n" --arg c "$HOME/fre" '.entries[$i].cwd = $c' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
out=$(errof trust "$id3n")
jq --arg i "$id3n" --arg c "$HOME/fresh" '.entries[$i].cwd = $c' "$REG" > "$T/reg.new" && cp "$T/reg.new" "$REG"
seen "trust prompt for $HOME/fre does not show" <<<"$out" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: a prompt naming another folder (its own path the start of it), nothing answered" || bad "trust refused: a prompt naming another folder (its own path the start of it), nothing answered" "other folder: $out"
# a folder New session would not take (others can write to it)
chmod o+w "$HOME/fresh"; out=$(errof trust "$id3n"); chmod o-w "$HOME/fresh"
seen "asctl trusts only a folder New session would take: $HOME/fresh is not yours, or others can write to it" <<<"$out" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: a folder others can write to, nothing answered" || bad "trust refused: a folder others can write to, nothing answered" "o+w: $out"
# its pane in copy mode (someone reading it): keys would scroll it
tm copy-mode -t "=fresh-$id3n:"; out=$(errof trust "$id3n"); tm send-keys -t "=fresh-$id3n:" -X cancel
seen "(its one pane, not in copy mode)" <<<"$out" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "trust refused: its pane in copy mode, nothing answered" || bad "trust refused: its pane in copy mode, nothing answered" "copy mode: $out"
asctl trust "$id3n" >/dev/null && claude_now "fresh-$id3n" >/dev/null && seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& last trusted | seen "trust prompt for $HOME/fresh: yes" && [ "$(last on | jq -r '.id4 + " " + .mode')" = "$id3n manual" ] \
	&& ok "trust: the prompt answered for its folder, its claude up, logged" || bad "trust: the prompt answered for its folder, its claude up, logged" "trust: $(last trusted) / $(last on)"
[ "$(jqe ".entries[\"$id3n\"].awaiting_trust")" = null ] && asctl list | seen -E "^$id3n  fresh-$id3n +on " \
	&& ok "trust: the mark gone once its claude is up" || bad "trust: the mark gone once its claude is up" "after trust: $(jqe ".entries[\"$id3n\"].awaiting_trust") / $(asctl list)"
# not trusted again (as if Claude Code forgot it): on waits again, Off closes it without --force
untrust() { grep -vxF "$HOME/fresh" "$HOME/fake-trusted" > "$T/ft"; cp "$T/ft" "$HOME/fake-trusted"; }
asctl off "$id3n" --force >/dev/null; untrust
out=$(asctl on "$id3n"); seen "^waiting: " <<<"$out" || stop "on of a favorite in a folder not trusted waits at the prompt" "$out"
asctl off "$id3n" >/dev/null && ! tm has-session -t "=fresh-$id3n" 2>/dev/null && [ "$(jqe ".entries[\"$id3n\"].awaiting_trust")" = null ] \
	&& last off | seen "its claude closed at Claude Code's prompt, not answered" && ! seen -xF "$HOME/fresh" "$HOME/fake-trusted" \
	&& ok "off of a claude at the trust prompt: closed without --force, the mark gone, nothing trusted" || bad "off of a claude at the trust prompt: closed without --force, the mark gone, nothing trusted" "off: $(last off) / $(jqe ".entries[\"$id3n\"].awaiting_trust")"
# No at the prompt, in its pane: its claude ended, not waiting any more
out=$(asctl on "$id3n"); seen "^waiting: " <<<"$out" || stop "on of a favorite in a folder not trusted waits at the prompt, again" "$out"
tm send-keys -t "=fresh-$id3n:" Enter  # No, exit: selected first
# shellcheck disable=SC2329  # run only through poll
nended() { asctl list | seen -E "^$id3n  fresh-$id3n +tmux up, claude ended \(1\)"; }
poll 5 nended && ok "a claude at the trust prompt that ended (No, in its pane): ended, not waiting" || bad "a claude at the trust prompt that ended (No, in its pane): ended, not waiting" "list: $(asctl list)"
# a start drops the mark of the one before, also when its claude then ends at once
tm kill-session -t "=fresh-$id3n"
touch "$HOME/fake-exit-at-once"; asctl on "$id3n" >/dev/null 2>&1; rm -f "$HOME/fake-exit-at-once"
[ "$(jqe ".entries[\"$id3n\"].awaiting_trust")" = null ] && ok "on: a start drops the mark of the one before" || bad "on: a start drops the mark of the one before" "mark: $(jqe ".entries[\"$id3n\"].awaiting_trust")"
echo "== new: a claude that ends at once"
n1=$(jq '.entries | length' "$REG"); touch "$HOME/fake-exit-at-once"
out=$(errof new "$HOME/proj" --name gone); rm -f "$HOME/fake-exit-at-once"
seen "claude exited 3" <<<"$out" && [ "$(jq '.entries | length' "$REG")" = "$n1" ] && ! tm ls -F '#{session_name}' | seen '^gone-' \
	&& ok "new, its claude ending at once: no favorite or tmux session left" || bad "new, its claude ending at once: no favorite or tmux session left" "ended at once: $out / $(jq -c '[.entries[].tmux]' "$REG")"
echo "== new: off and on before a first message"
asctl off "$idn" >/dev/null; asctl on "$idn" >/dev/null
claude_now "proj-$idn" >/dev/null && lastargs | seen -- "--session-id $sn " \
	&& ok "new, off and on before a first message: started again as new" || bad "new, off and on before a first message: started again as new" "on again: $(lastargs)"
for x in "$idn" "$id2n" "$id3n"; do asctl off "$x" --force >/dev/null; asctl forget "$x" >/dev/null; done
}

case_rc_now() {
echo "== rc now: the menu and the input box on screens drawn by hand (asc/rclive.py)"
# The menu by its shape and mark, on screens drawn by hand (each its own check).
mt=$(python3 -I - "$REPO" <<'EOF'
import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive as r
R = "─" * 40
def scr(*rows): return "\n".join(rows) + "\n"
box = [R, "❯\xa0/remote-control", R, "  [ status ]"]
menu = "  \x1b[38;5;153m❯ /\x1b[1mremote-control\x1b[0m      Disconnect Remote Control"
before = scr("hello", "  notice", R, "❯\xa0", R, "  [ status ]")
print("found" if r.offers_cmd(scr("hello", menu, *box), before) else "-")
print("history" if r.takes(scr("❯ /remote-control", "  notice", *box), before) is None else "-")
print("two" if r.takes(scr(menu, menu.replace("Disconnect", "Quoted"), *box), before) == () else "-")
print("indented" if r.takes(scr("hello", "  notice", R, "  ❯ /remote-control", R, "  [ status ]"), before) is None else "-")
print("path" if r.entries(scr("hello", "  /srv/x/proj  main", *box), before) == [] else "-")
print("link" if r.plain("at \x1b]8;id=a;https://x.example/\x1b\\https://x.example/\x1b]8;;\x1b\\ now") == "at https://x.example/ now" else "-")
EOF
)
grep -qx found <<<"$mt" && ok "menu detection: the entry marked ❯ above the box is the one Enter takes" || bad "menu detection: the entry marked ❯ above the box is the one Enter takes"
grep -qx history <<<"$mt" && ok "menu detection: a prompt in the transcript (not indented) is not a menu entry" || bad "menu detection: a prompt in the transcript (not indented) is not a menu entry"
grep -qx two <<<"$mt" && ok "menu detection: two entries marked (one a quote in claude's answer): asctl cannot tell" || bad "menu detection: two entries marked (one a quote in claude's answer): asctl cannot tell"
grep -qx indented <<<"$mt" && ok "menu detection: claude's own input line, even indented, is not a menu entry" || bad "menu detection: claude's own input line, even indented, is not a menu entry"
grep -qx path <<<"$mt" && ok "menu detection: a plugin's line starting with a path is not a menu entry" || bad "menu detection: a plugin's line starting with a path is not a menu entry"
grep -qx link <<<"$mt" && ok "menu detection: a link (OSC 8) is read as its text" || bad "menu detection: a link (OSC 8) is read as its text"
# A real 2.1.318 screen (tests/asc/screens: a capture's last rows, names and links rewritten): the
# menu above the box, a status line under it, a plugin's band, prompts in the transcript.
rs=$(python3 -I - "$REPO" <<'EOF'
import os, sys; sys.path.insert(0, sys.argv[1]); from asc import rclive as r
d = os.path.join(sys.argv[1], "tests", "asc", "screens")
b, m = (open(os.path.join(d, f"2.1.318-{n}.txt"), encoding="utf-8").read() for n in ("before", "menu"))
print("box" if r.prompt_text(b) == "" and r.prompt_text(m) == "/remote-control" else "-")
print("offers" if r.offers_cmd(m, b) else "-")
print("seen" if r.no_menu(b, b) is None and r.no_menu(m, b) else "-")
EOF
)
grep -qx box <<<"$rs" && ok "a real 2.1.318 screen: its input box found, empty before, the command after" || bad "a real 2.1.318 screen: its input box found, empty before, the command after" "2.1.318 screen: the input box"
grep -qx offers <<<"$rs" && ok "a real 2.1.318 screen: the menu above the box takes /remote-control on Enter" || bad "a real 2.1.318 screen: the menu above the box takes /remote-control on Enter" "2.1.318 screen: the menu above the box"
grep -qx seen <<<"$rs" && ok "a real 2.1.318 screen: on and rename see that menu, and nothing on the screen before" || bad "a real 2.1.318 screen: on and rename see that menu, and nothing on the screen before" "2.1.318 screen: no_menu"
# Setup: a favorite of a past conversation, rc off with the title "My chat" saved, its claude on
# and idle; the claude log from here on.
server_up
: > "$HOME/claude-args.log"
SR=22222222-3333-4444-8555-000000000033
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SR" > "$(tnew "$SR" "$W")"
asctl fav "$SR" --name rcnow >/dev/null || stop "a favorite for rc now"
idr=$(jq -r --arg s "$SR" '.entries[] | select(.session_id == $s) | .id4' "$REG")
{ asctl rc "$idr" on --title "My chat" && asctl rc "$idr" off; } >/dev/null || stop "rc off, the title My chat saved"
asctl on "$idr" >/dev/null && claude_in "rcnow-$idr" >/dev/null || stop "a claude for rc now"
echo "== rc now: typed into an idle claude (asc/rclive.py)"
pane=$(tm list-panes -t "=rcnow-$idr:" -F '#{pane_id}')
bridge() { jq -r 'select(.name == "rcnow-'"$idr"'") | .bridgeSessionId // ""' "$HOME"/.claude/sessions/*.json; }
screen() { tm capture-pane -p -t "$pane"; }
out=$(asctl rc "$idr" on); [ "$out" = "rcnow-$idr: rc on, title 'My chat', live now; claude.ai's title is its claude's own name 'rcnow-$idr' until its next start, which sets 'My chat' (asctl restart $idr)" ] \
	&& [ -n "$(bridge)" ] && seen -x "pid=[0-9]* line: /remote-control" "$HOME/claude-args.log" && ! seen 'message: ' "$HOME/claude-args.log" \
	&& ok "rc on: /remote-control alone (Claude Code 2.1.347 sends any text after it to Claude), confirmed from the session file; a title not claude's name said as from its next start" || bad "rc on: /remote-control alone (Claude Code 2.1.347 sends any text after it to Claude), confirmed from the session file; a title not claude's name said as from its next start" "rc on live: $out / $(bridge) / $(screen | tail -6 | tr "\n" "|")"
out=$(asctl rc "$idr" on); seen 'live already' <<<"$out" && [ "$(grep -c 'line: /remote-control' "$HOME/claude-args.log")" = 1 ] && ok "rc on while live: nothing typed" || bad "rc on while live: nothing typed" "rc on again: $out"
out=$(asctl rc "$idr" off); seen 'off now' <<<"$out" && [ -z "$(bridge)" ] && seen 'rc: disconnected' "$HOME/claude-args.log" && [ "$(jqe ".entries[\"$idr\"].rc")" = false ] \
	&& ok "rc off: the dialog, Disconnect selected and confirmed" || bad "rc off: the dialog, Disconnect selected and confirmed" "rc off live: $out / $(bridge)"
tm send-keys -t "$pane" -l "half typed"; sleep 0.5
out=$(asctl rc "$idr" on); seen 'not changed now: something is typed in its prompt' <<<"$out" && [ -z "$(bridge)" ] && screen | seen 'half typed' \
	&& [ "$(jqe ".entries[\"$idr\"].rc")" = true ] && ok "text in its prompt: nothing typed, the setting saved for the next start" || bad "text in its prompt: nothing typed, the setting saved for the next start" "typed prompt: $out / $(screen | tail -3)"
tm send-keys -t "$pane" BSpace BSpace BSpace BSpace BSpace BSpace BSpace BSpace BSpace BSpace; sleep 0.5
touch "$HOME/fake-busy"; flagged
out=$(asctl rc "$idr" on); seen 'not changed now: claude is busy' <<<"$out" && [ -z "$(bridge)" ] && ok "busy: nothing typed" || bad "busy: nothing typed" "busy: $out"
rm -f "$HOME/fake-busy"; flagged
tm copy-mode -t "$pane"
out=$(asctl rc "$idr" on); seen 'not changed now: its pane is in copy mode' <<<"$out" && [ -z "$(bridge)" ] && ok "copy mode: nothing typed" || bad "copy mode: nothing typed" "copy mode: $out"
tm send-keys -t "$pane" -X cancel
touch "$HOME/fake-rc-ask"
out=$(asctl rc "$idr" on); seen -F "from its next start; not changed now: Claude Code asked a question instead (its one-time Enable Remote Control?); closed it, nothing chosen: answer it once in its pane (/remote-control there)" <<<"$out" \
	&& [ -z "$(bridge)" ] && seen 'rc: asked, closed' "$HOME/claude-args.log" && ! seen 'rc: asked, enabled' "$HOME/claude-args.log" \
	&& python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive; sys.exit(rclive.prompt_text(rclive.steady(sys.argv[2])) != "")' "$REPO" "$pane" \
	&& ok "rc on, Claude Code's one-time question instead: closed with Esc, nothing chosen, said" || bad "rc on, Claude Code's one-time question instead: closed with Esc, nothing chosen, said" "asked: $out / bridge $(bridge) / $(grep 'asked' "$HOME/claude-args.log") / $(screen | grep -v '^$' | tail -6 | tr "\n" "|")"
rm -f "$HOME/fake-rc-ask"
out=$(asctl rc "$idr" on --title "rcnow-$idr" --next-start); seen 'from its next start$' <<<"$out" && [ -z "$(bridge)" ] && ok "--next-start: only the setting" || bad "--next-start: only the setting" "--next-start: $out"
touch "$HOME/fake-hint"; tm send-keys -t "$pane" x BSpace; sleep 0.5
screen | seen 'Try "fix lint"' && out=$(asctl rc "$idr" on) && [ "$out" = "rcnow-$idr: rc on, title 'rcnow-$idr', live now" ] && [ -n "$(bridge)" ] \
	&& ok "a dim placeholder counts as an empty prompt; the title claude's own name: nothing more said" || bad "a dim placeholder counts as an empty prompt; the title claude's own name: nothing more said" "placeholder: $out"
rm -f "$HOME/fake-hint"
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 4 ] && [ "$(grep -c 'line: /remote-control$' "$HOME/claude-args.log")" = 4 ] && ! seen 'message: ' "$HOME/claude-args.log" \
	&& ok "nothing else ever reached its prompt (rc now: four /remote-control alone, besides /rename; no message)" || bad "nothing else ever reached its prompt (rc now: four /remote-control alone, besides /rename; no message)" "lines: $(grep 'line: \|message: ' "$HOME/claude-args.log")"
asctl off "$idr" --force >/dev/null; asctl forget "$idr" >/dev/null
}

# Claude Code's login gone (asc/login.py, item 36), per claude: real claudes lose it one at a
# time, and others keep remote control meanwhile. First its reading, on transcripts written by
# hand; then two favorites' claudes, both with rc live from their start: one loses its login (the
# fake drops its rc and writes Claude Code's line), the other keeps rc; the watcher says it once,
# the page's state names that claude, rc on reads claude's "Run /login" answer; a new login (the
# credentials file's time) ends it, rc back by itself; then once more, ended by its claude ending.
# The credentials file is this HOME's, empty: only its time is ever read. Last in the list: its
# watcher runs leave events and memory samples that earlier cases (events, watcher_memory) count.
case_logout() {
# it writes and removes ~/.claude/.credentials.json: only ever this suite's own HOME
case $HOME in "$T"/*) ;; *) stop "HOME is the suite's own for the logout case" "HOME=$HOME" ;; esac
echo "== logged out: Claude Code's own lines read (asc/login.py)"
mkdir -p "$HOME/.claude/projects/-unit" "$HOME/.claude/projects/-unitx"
lu=$(python3 -I - "$REPO" "$HOME/.claude/projects/-unit" <<'EOF'
import json, os, sys
sys.path.insert(0, sys.argv[1]); from asc import login
d = sys.argv[2]
GONE = "Remote Control disconnected — OAuth token unavailable — run /login to restore Remote Control"
# each row as Claude Code writes it: "is active" a bridge_status line, a command's answer a
# local_command one, the others informational (or the subtype given)
def sub(c): return "bridge_status" if c.startswith("/remote-control is active") else "local_command" if c.startswith("<local-command") else "informational"
def tr(sid, *rows, at=d, pad=0):
    with open(os.path.join(at, sid + ".jsonl"), "w") as f:
        f.write('{"type":"system","content":"Remote Control disconnected — OAuth' + "\n")  # a line cut short, as a read from the middle meets one
        for kind, ts, c, *s in rows:
            row = {"type": kind, "subtype": s[0] if s else sub(c), "timestamp": ts, "content": c}
            f.write(json.dumps(row if ts else {k: v for k, v in row.items() if k != "timestamp"}) + "\n")
        for i in range(pad):  # a conversation going on after it, with nothing about remote control
            f.write(json.dumps({"type": "user", "message": {"content": "x" * 1000}}) + "\n")
A, B = "2026-12-24T06:09:47.437Z", "2026-12-24T07:00:00.000Z"
tA, tB = 1798092587, 1798095600  # A and B in whole epoch seconds
tr("a1", ("system", A, GONE))
tr("a2", ("system", A, GONE), ("system", B, "/remote-control is active · Continue here"))
tr("a3", ("system", A, GONE), ("system", B, "<local-command-stdout>Remote Control disconnected.</local-command-stdout>"))
tr("a4", ("system", A, "/remote-control is active"), ("system", B, "Remote Control disconnected — Claude.ai login expired — run /login to restore Remote Control"))
tr("a5", ("system", A, "<local-command-stdout>/remote-control requires a claude.ai subscription. Run /login to sign in with your claude.ai account.</local-command-stdout>"))
tr("a6", ("system", "today", GONE))
tr("a7", ("user", A, GONE))
tr("a8", ("system", A, "Remote Control disconnected — Remote Control server rejected the request (HTTP 403) — run /remote-control to retry"))
tr("a9", ("system", "2026-12-24T06:09:47", GONE))  # no zone: not a time asctl can place
tr("a10", ("system", None, GONE))  # no timestamp at all
# a claude's own summary of its work quoting Claude Code's lines: not Claude Code's line
tr("q1", ("system", A, "Working on asctl: it reads " + GONE + " from the transcript", "away_summary"))
tr("q2", ("system", A, GONE), ("system", B, "Next: what to do after Remote Control disconnected in a claude", "away_summary"))
tr("q3", ("system", A, GONE), ("system", B, "Remote Control disconnected — OAuth token unavailable — run /login", "bridge_status"))
tr("q4", ("system", A, "quoted: " + GONE))  # informational, but not starting with Claude Code's words
tr("big", ("system", A, GONE), pad=1100)  # 1.1 MB after it: past the end a first read takes
tr("two", ("system", B, GONE))  # in two folders: this one's line is the newer
tr("two", ("system", A, "/remote-control is active"), at=d + "x")
g = login.gone
print("line" if g("a1") == (tA, "OAuth token unavailable") else "-")
print("later" if g("a2") is None and g("a3") is None and g("a8") is None else "-")
print("expired" if g("a4") == (tB, "Claude.ai login expired") else "-")
print("bad" if g("a6") is None and g("a7") is None and g("a9") is None and g("a10") is None and g("none") is None else "-")
print("quoted" if g("q1") is None and g("q2") == (tA, "OAuth token unavailable") and g("q3") == (tA, "OAuth token unavailable") and g("q4") is None else "-")
print("tail" if g("big") is None and os.path.getsize(os.path.join(d, "big.jsonl")) > 1100000 else "-")
# read on where the last read stopped: a line followed by more than a first read takes is kept;
# a line still being written (no newline) waits; a transcript replaced is read from its end again
p = os.path.join(d, "grow.jsonl")
tr("grow", ("system", A, "/remote-control is active"))
seen = {}; g("grow", None, seen); m1 = seen[p]
with open(p, "a") as f:
    f.write(json.dumps({"type": "system", "subtype": "informational", "timestamp": B, "content": GONE}))  # no newline yet
seen = {}; x1 = g("grow", {p: m1}, seen); m2 = seen[p]
with open(p, "a") as f:
    f.write("\n" + "".join(json.dumps({"type": "user", "message": {"content": "x" * 1000}}) + "\n" for i in range(1100)))
seen = {}; x2 = g("grow", {p: m2}, seen); m3 = seen[p]
print("grow" if x1 is None and m2["off"] == m1["off"] and x2 == (tB, "OAuth token unavailable") and m3["off"] == os.path.getsize(p)
      and g("grow", {p: m3}) == (tB, "OAuth token unavailable") and g("grow") is None else "-")
# another file in its place, longer than where the read stopped, its line before that point: its own end read
pad = json.dumps({"type": "user", "message": {"content": "y" * 1000}}) + "\n"
with open(os.path.join(d, "new.jsonl"), "w") as f:
    f.write(pad * (m3["off"] // len(pad) - 2) + json.dumps({"type": "system", "subtype": "informational", "timestamp": A, "content": GONE}) + "\n" + pad * 3)
os.replace(os.path.join(d, "new.jsonl"), p)
r1 = g("grow", {p: m3})
seen = {}; g("grow", None, seen); m4 = seen[p]
with open(p, "r+") as f:  # the same file cut, and written again shorter than where the read stopped
    f.truncate(0); f.write(json.dumps({"type": "system", "subtype": "informational", "timestamp": B, "content": GONE}) + "\n")
r2 = g("grow", {p: m4})
print("replaced" if r1 == (tA, "OAuth token unavailable") and m4["last"] == (tA, "OAuth token unavailable") and r2 == (tB, "OAuth token unavailable") else "-")
mc = login.memos_checked
print("memos" if mc({p: dict(m3, last=list(m3["last"]))}) == {p: m3} and mc({p: {"ino": 1, "off": 0, "last": None}}) == {p: {"ino": 1, "off": 0, "last": None}}
      and all(mc({p: v}) == {} for v in ({"ino": "1", "off": 0, "last": None}, {"ino": 1, "off": -1, "last": None}, {"ino": 1, "off": 0, "last": [1]},
                                         {"ino": 1, "off": 0, "last": ["1", None]}, None)) and mc([]) == {} else "-")
print("two" if g("two") == (tB, "OAuth token unavailable") else "-")
cred = os.path.expanduser("~/.claude/.credentials.json")
open(cred, "w").close(); os.utime(cred, (tA - 60, tA - 60))
s = lambda sid, rc=False: {"session_id": sid, "rc": rc, "name": "n-" + sid}
c = lambda sid, t: {"sid": sid, "name": "n-" + sid, "since": t}
print("answer" if login.state([s("a5")]) is None else "-")
print("nosid" if login.state([{"session_id": None, "rc": False, "name": "x"}]) is None else "-")
print("state" if login.state([s("a1"), s("a2")]) == {"since": tA, "why": "OAuth token unavailable", "claudes": [c("a1", tA)]} else "-")
print("first" if login.state([s("a4"), s("a1")]) == {"since": tA, "why": "OAuth token unavailable", "claudes": [c("a1", tA), c("a4", tB)]} else "-")
print("others" if login.state([s("a1"), s("a2", True)]) == {"since": tA, "why": "OAuth token unavailable", "claudes": [c("a1", tA)]} else "-")
print("rc" if login.state([s("a1", True)]) is None else "-")
prev = {"since": tA, "why": "w", "claudes": [c("a1", tA), c("a4", tB)]}
print("rcclear" if login.cleared(prev, [s("a1", True), s("a4")]) == {"since": tB, "why": "w", "claudes": [c("a4", tB)]} else "-")
print("ended" if login.cleared(prev, [s("a4")]) == {"since": tB, "why": "w", "claudes": [c("a4", tB)]} and login.cleared(prev, []) is None
      and login.cleared(None, [s("a1")]) is None else "-")
print("boundary" if login.cleared(prev, [s("a1"), s("a4")], at=tB) is None and login.cleared(prev, [s("a1"), s("a4")], at=tB - 1) == {"since": tB, "why": "w", "claudes": [c("a4", tB)]} else "-")
os.utime(cred, (tA + 0.2, tA + 0.2))  # written in the line's second, before it: the same second for both
print("second" if login.state([s("a1")]) is None and login.cleared(prev, [s("a1")]) is None else "-")
os.utime(cred, (tA + 60, tA + 60))
print("login" if login.state([s("a1")]) is None and login.cleared(prev, [s("a1"), s("a4")]) == {"since": tB, "why": "w", "claudes": [c("a4", tB)]} else "-")
os.unlink(cred)
print("nofile" if login.login_at() is None and login.state([s("a1")]) == {"since": tA, "why": "OAuth token unavailable", "claudes": [c("a1", tA)]} else "-")
ok = login.checked(prev) == prev and login.checked(dict(prev, why="w" * 300))["why"] == "w" * 200 \
    and login.checked(dict(prev, claudes=[dict(c("a1", tA), name="n" * 300)]))["claudes"][0]["name"] == "n" * 200
print("checked" if ok and all(login.checked(x) is None for x in (None, [], dict(prev, since="1"), dict(prev, claudes=[]),
      dict(prev, claudes=[{"sid": "a1", "name": 5, "since": tA}]), dict(prev, why=None))) else "-")
EOF
)
grep -qx line <<<"$lu" && ok "logged out: Claude Code's \"run /login\" line, its time and its words" || bad "logged out: Claude Code's \"run /login\" line, its time and its words" "$lu"
grep -qx later <<<"$lu" && ok "logged out: not after a later line that rc is on or off, nor for a disconnect of another reason" || bad "logged out: not after a later line that rc is on or off, nor for a disconnect of another reason" "$lu"
grep -qx expired <<<"$lu" && ok "logged out: \"Claude.ai login expired\", after rc was on" || bad "logged out: \"Claude.ai login expired\", after rc was on" "$lu"
grep -qx bad <<<"$lu" && ok "logged out: not from a line with no time (or none that can be placed), not a system line's, or no transcript" || bad "logged out: not from a line with no time (or none that can be placed), not a system line's, or no transcript" "$lu"
grep -qx quoted <<<"$lu" && ok "logged out: Claude Code's own lines only, by their kind: a claude's summary quoting them, or a line not starting with them, counts for nothing" || bad "logged out: Claude Code's own lines only, by their kind: a claude's summary quoting them, or a line not starting with them, counts for nothing" "$lu"
grep -qx tail <<<"$lu" && ok "logged out: only the end of a transcript is read" || bad "logged out: only the end of a transcript is read" "$lu"
grep -qx two <<<"$lu" && ok "logged out: a conversation in two folders goes by its newest line" || bad "logged out: a conversation in two folders goes by its newest line" "$lu"
grep -qx grow <<<"$lu" && ok "logged out: a read goes on where the last stopped, however much came after its line; a line half written waits" || bad "logged out: a read goes on where the last stopped, however much came after its line; a line half written waits" "$lu"
grep -qx replaced <<<"$lu" && ok "logged out: a transcript replaced or cut read from its end again" || bad "logged out: a transcript replaced or cut read from its end again" "$lu"
grep -qx memos <<<"$lu" && ok "logged out: where reads stopped, read back checked, a broken one left out" || bad "logged out: where reads stopped, read back checked, a broken one left out" "$lu"
grep -qx nosid <<<"$lu" && ok "logged out: not a session file with no session id" || bad "logged out: not a session file with no session id" "$lu"
grep -qx answer <<<"$lu" && ok "logged out: not from /remote-control's \"Run /login\" answer alone" || bad "logged out: not from /remote-control's \"Run /login\" answer alone" "$lu"
grep -qx state <<<"$lu" && ok "logged out: the claude with its line, since then, when the login is older" || bad "logged out: the claude with its line, since then, when the login is older" "$lu"
grep -qx first <<<"$lu" && ok "logged out: every such claude, the first to lose it first" || bad "logged out: every such claude, the first to lose it first" "$lu"
grep -qx others <<<"$lu" && ok "logged out: whatever other claudes show (they lose it one at a time)" || bad "logged out: whatever other claudes show (they lose it one at a time)" "$lu"
grep -qx rc <<<"$lu" && ok "logged out: not a claude that has rc now" || bad "logged out: not a claude that has rc now" "$lu"
grep -qx rcclear <<<"$lu" && ok "the page: a claude with rc again left out at once" || bad "the page: a claude with rc again left out at once" "$lu"
grep -qx ended <<<"$lu" && ok "the page: a claude that ended left out; none left, no note" || bad "the page: a claude that ended left out; none left, no note" "$lu"
grep -qx boundary <<<"$lu" && ok "the page: a claude that lost it at the login's second or before left out" || bad "the page: a claude that lost it at the login's second or before left out" "$lu"
grep -qx second <<<"$lu" && ok "logged out: the line and the login compared to the second, the same for the watcher and the page" || bad "logged out: the line and the login compared to the second, the same for the watcher and the page" "$lu"
grep -qx login <<<"$lu" && ok "logged out: over once the login is newer" || bad "logged out: over once the login is newer" "$lu"
grep -qx nofile <<<"$lu" && ok "logged out: no credentials file, the lines alone" || bad "logged out: no credentials file, the lines alone" "$lu"
grep -qx checked <<<"$lu" && ok "logged out: a state read back checked, a broken one none" || bad "logged out: a state read back checked, a broken one none" "$lu"
rm -rf "${HOME:?}/.claude/projects/-unit" "${HOME:?}/.claude/projects/-unitx"
echo "== logged out: the watcher says it once, rc on reads claude's answer"
server_up
: > "$HOME/claude-args.log"
: > "$HOME/.claude/.credentials.json"; touch -d '-1 hour' "$HOME/.claude/.credentials.json"
SL=22222222-3333-4444-8555-000000000036
SK=22222222-3333-4444-8555-000000000037
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SL" > "$(tnew "$SL" "$W")"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SK" > "$(tnew "$SK" "$W")"
asctl fav "$SL" --name lout >/dev/null && asctl fav "$SK" --name lkeep >/dev/null || stop "two favorites for logged out"
il=$(jq -r --arg s "$SL" '.entries[] | select(.session_id == $s) | .id4' "$REG")
ik=$(jq -r --arg s "$SK" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl rc "$il" on --next-start >/dev/null && asctl on "$il" >/dev/null && claude_in "lout-$il" >/dev/null || stop "a claude with rc for logged out"
asctl rc "$ik" on --next-start >/dev/null && asctl on "$ik" >/dev/null && claude_in "lkeep-$ik" >/dev/null || stop "a second claude with rc"
bridge() { jq -r 'select(.name == "'"$1"'") | .bridgeSessionId // ""' "$HOME"/.claude/sessions/*.json; }
[ -n "$(bridge "lout-$il")" ] && [ -n "$(bridge "lkeep-$ik")" ] || stop "their rc live from their start"
page() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from asc import dash; print(json.dumps(dash.snapshot()[0]["logout"]))' "$REPO"; }
# a session file left by a claude gone long ago (no such process), of a conversation whose last line says its login is gone
SG=22222222-3333-4444-8555-000000000038
mkdir -p "$HOME/.claude/projects/-gone"
printf '{"type":"system","subtype":"informational","timestamp":"%s","content":"Remote Control disconnected — OAuth token unavailable — run /login to restore Remote Control"}\n' "$(date -u +%FT%T.000Z)" > "$HOME/.claude/projects/-gone/$SG.jsonl"
sfile 4000000 "$SG" 1
o0=$(evn logout); i0=$(evn login)
watch; r=$?; [ "$r" = 0 ] && [ "$(evn logout)" = "$o0" ] && [ "$(evn login)" = "$i0" ] && [ "$(jq -c .logout "$SD/watch.json")" = null ] && [ "$(page)" = null ] \
	&& ok "logged in: nothing said, not for a session file of a claude long gone" || bad "logged in: nothing said, not for a session file of a claude long gone" "logged in: $(jq -c .logout "$SD/watch.json") / $(page)"
touch "$HOME/fake-logged-out-$SL"; flagged
poll 5 seen 'rc: logged out' "$HOME/claude-args.log" || stop "the fake claude logged out"
watch; watch
[ "$(evn logout)" = $((o0 + 1)) ] && last logout | seen -F "Claude Code's login expired: remote control dropped in lout-$il (OAuth token unavailable); /login in any claude, and the others reconnect by themselves" \
	&& [ "$(last logout | jq -r .by)" = watch ] && [ "$(last logout | jq -r .id4)" = null ] && [ -n "$(bridge "lkeep-$ik")" ] \
	&& ok "logged out: one event of no favorite, naming the claude, however many runs see it, while another keeps rc" || bad "logged out: one event of no favorite, naming the claude, however many runs see it, while another keeps rc" "logout events: $(evn logout) / $(last logout) / keep: $(bridge "lkeep-$ik")"
jq -e --arg s "$SL" '.logout.since > now - 60 and .logout.why == "OAuth token unavailable" and ([.logout.claudes[].sid] == [$s])' "$SD/watch.json" >/dev/null \
	&& [ "$(page | jq -c '[.why, [.claudes[].name]]')" = "[\"OAuth token unavailable\",[\"lout-$il\"]]" ] \
	&& ok "logged out: kept for the page, since when, why and which claudes" || bad "logged out: kept for the page, since when, why and which claudes" "state: $(jq -c .logout "$SD/watch.json") / $(page)"
# its claude goes on working: more than a first read takes after its line (as real ones did, 8 to 12 MB)
python3 -I -c 'import json, sys
with open(sys.argv[1], "a") as f:
    f.write("".join(json.dumps({"type": "user", "message": {"content": "x" * 1000}}) + "\n" for i in range(1100)))' "$HOME/.claude/projects/-fake/$SL.jsonl"
watch
[ "$(evn login)" = "$i0" ] && jq -e --arg s "$SL" '[.logout.claudes[].sid] == [$s]' "$SD/watch.json" >/dev/null \
	&& jq -e --arg p "$HOME/.claude/projects/-fake/$SL.jsonl" --argjson n "$(stat -c %s "$HOME/.claude/projects/-fake/$SL.jsonl")" '.rclines[$p].off == $n' "$SD/watch.json" >/dev/null \
	&& ok "logged out: still seen after its claude wrote more than a first read takes (the watcher reads on where it stopped)" || bad "logged out: still seen after its claude wrote more than a first read takes (the watcher reads on where it stopped)" "after more: $(evn login) / $(jq -c '[.logout, (.rclines | length)]' "$SD/watch.json")"
out=$(asctl rc "$il" on); seen -F "not changed now: Claude Code is logged out (claude answered: Run /login); /login in any claude brings remote control back in all of them" <<<"$out" \
	&& [ -z "$(bridge "lout-$il")" ] && ok "rc on logged out: claude's \"Run /login\" said as logged out, never \"check claude.ai\"" || bad "rc on logged out: claude's \"Run /login\" said as logged out, never \"check claude.ai\"" "rc on: $out"
out=$(asctl rc "$il" on); seen -F "Claude Code is logged out (claude answered: Run /login)" <<<"$out" && [ "$(grep -c 'line: /remote-control$' "$HOME/claude-args.log")" = 2 ] \
	&& ok "rc on logged out again: typed again, said again" || bad "rc on logged out again: typed again, said again" "rc on again: $out"
rm -f "$HOME/fake-logged-out-$SL"; touch "$HOME/.claude/.credentials.json"; flagged
[ "$(page)" = null ] && ok "a new login: the page's note goes at once, before the watcher runs" || bad "a new login: the page's note goes at once, before the watcher runs" "page: $(page)"
watch; watch
[ "$(evn login)" = $((i0 + 1)) ] && last login | seen -F "Claude Code is logged in again: its claudes reconnect remote control by themselves" && [ "$(jq -c .logout "$SD/watch.json")" = null ] \
	&& [ -n "$(bridge "lout-$il")" ] && ok "a new login: one event, the state gone, rc back by itself (nothing typed)" || bad "a new login: one event, the state gone, rc back by itself (nothing typed)" "login: $(evn login) / $(jq -c .logout "$SD/watch.json") / $(bridge "lout-$il")"
asctl rc "$il" off >/dev/null && [ -z "$(bridge "lout-$il")" ] || stop "rc off after the login"
out=$(asctl rc "$il" on); seen -F "live now" <<<"$out" && [ -n "$(bridge "lout-$il")" ] \
	&& ok "rc on after the login: on; the older \"Run /login\" answers not taken for this one" || bad "rc on after the login: on; the older \"Run /login\" answers not taken for this one" "rc on after login: $out"
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 4 ] && ok "nothing else typed: rc on twice logged out, off and on after, nothing in the claude that kept rc, no reconnect by asctl" || bad "nothing else typed: rc on twice logged out, off and on after, nothing in the claude that kept rc, no reconnect by asctl" "lines: $(grep 'line: ' "$HOME/claude-args.log")"
touch "$HOME/fake-logged-out-$SL"; flagged
# shellcheck disable=SC2329  # run only through poll
twice() { [ "$(grep -c 'rc: logged out' "$HOME/claude-args.log")" -ge 2 ]; }
poll 5 twice || stop "the fake claude logged out again"
watch
[ "$(evn logout)" = $((o0 + 2)) ] || stop "logged out again"
asctl off "$il" --force >/dev/null
watch
[ "$(evn login)" = $((i0 + 1)) ] && [ "$(jq -c .logout "$SD/watch.json")" = null ] \
	&& ok "its claude ended, no new login: the state gone, no login event" || bad "its claude ended, no new login: the state gone, no login event" "ended: $(evn login) / $(last login) / $(jq -c .logout "$SD/watch.json")"
rm -f "$HOME/fake-logged-out-$SL" "$HOME/.claude/sessions/4000000.json"; rm -rf "${HOME:?}/.claude/projects/-gone"
asctl off "$ik" --force >/dev/null; asctl forget "$il" >/dev/null; asctl forget "$ik" >/dev/null
rm -f "$HOME/.claude/.credentials.json" "$(tfile "$SL")" "$(tfile "$SK")"
}

# rc off through a command menu drawn in other ways (split off case rc_now, whose checks before
# these take 12 s). Setup: a favorite of its own conversation (rcnow2), rc on (live from its
# start, as rc_now leaves it here), its claude idle; the claude log from here on.
case_rc_menu_off() {
server_up
: > "$HOME/claude-args.log"
SR=22222222-3333-4444-8555-000000000034
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SR" > "$(tnew "$SR" "$W")"
asctl fav "$SR" --name rcnow2 >/dev/null || stop "a favorite for rc off through a menu"
idr=$(jq -r --arg s "$SR" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl rc "$idr" on --next-start >/dev/null && asctl on "$idr" >/dev/null && claude_in "rcnow2-$idr" >/dev/null || stop "a claude with rc live for rc off through a menu"
echo "== rc off through a command menu drawn in other ways (asc/rclive.py)"
pane=$(tm list-panes -t "=rcnow2-$idr:" -F '#{pane_id}')
bridge() { jq -r 'select(.name == "rcnow2-'"$idr"'") | .bridgeSessionId // ""' "$HOME"/.claude/sessions/*.json; }
empty() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive; sys.exit(rclive.prompt_text(rclive.screen(sys.argv[2])) != "")' "$REPO" "$pane"; }
touch "$HOME/fake-menu-first"
out=$(asctl rc "$idr" off); seen "not changed now: its command menu did not offer /remote-control for Enter (it offered: ❯ /remote-controller   a plugin's command); nothing was sent" <<<"$out" && [ -n "$(bridge)" ] && empty \
	&& ! seen 'remote-controller' "$HOME/claude-args.log" && ok "off: another command marked first in the menu: Enter not pressed, the prompt cleared, what it offered named" || bad "off: another command marked first in the menu: Enter not pressed, the prompt cleared, what it offered named" "menu first: $out"
rm -f "$HOME/fake-menu-first"
touch "$HOME/fake-menu-slow"
out=$(asctl rc "$idr" off); rm -f "$HOME/fake-menu-slow"
seen 'live now\|off now' <<<"$out" && [ -z "$(bridge)" ] && ok "off: a menu drawn a moment after the typed text is waited for" || bad "off: a menu drawn a moment after the typed text is waited for" "slow menu: $out"
asctl rc "$idr" on >/dev/null
# Claude 2.1.318 draws the menu above the box; a status line and plugins draw any number of lines
# on both sides, one changing on its own, rules among them.
touch "$HOME/fake-menu-above" "$HOME/fake-plugins"; tm send-keys -t "$pane" x BSpace; sleep 0.5
out=$(asctl rc "$idr" off); seen 'off now' <<<"$out" && [ -z "$(bridge)" ] && empty \
	&& ok "off: the menu above the box, plugin lines around it: the entry Enter takes found" || bad "off: the menu above the box, plugin lines around it: the entry Enter takes found" "menu above: $out / $(screen | tail -12)"
out=$(asctl rc "$idr" on); seen 'live now' <<<"$out" && [ -n "$(bridge)" ] \
	&& ok "on: plugin lines around the box (one changing, rules among them) are not a menu" || bad "on: plugin lines around the box (one changing, rules among them) are not a menu" "on with plugins: $out"
touch "$HOME/fake-menu-first"
out=$(asctl rc "$idr" off); seen "not changed now: its command menu did not offer /remote-control for Enter (it offered: ❯ /remote-controller   a plugin's command); nothing was sent" <<<"$out" && [ -n "$(bridge)" ] && empty \
	&& ok "off: the menu above the box, another command marked: Enter not pressed" || bad "off: the menu above the box, another command marked: Enter not pressed" "menu above, another first: $out"
rm -f "$HOME/fake-menu-first"; touch "$HOME/fake-menu-unmarked"
out=$(asctl rc "$idr" off); seen "not changed now: its command menu did not offer /remote-control for Enter (asctl cannot tell which entry Enter takes); nothing was sent" <<<"$out" && [ -n "$(bridge)" ] && empty \
	&& ok "off: several entries, none marked: Enter not pressed" || bad "off: several entries, none marked: Enter not pressed" "unmarked: $out"
touch "$HOME/fake-menu-one"
out=$(asctl rc "$idr" off); seen 'off now' <<<"$out" && [ -z "$(bridge)" ] && ok "off: one entry, none marked: the one Enter takes" || bad "off: one entry, none marked: the one Enter takes" "one unmarked: $out"
rm -f "$HOME/fake-menu-unmarked" "$HOME/fake-menu-one" "$HOME/fake-menu-above" "$HOME/fake-plugins"
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 5 ] && ok "nothing else ever reached its prompt (rc off through a menu: five rc lines, besides /rename)" || bad "nothing else ever reached its prompt (rc off through a menu: five rc lines, besides /rename)" "lines: $(grep 'line: ' "$HOME/claude-args.log")"
asctl off "$idr" --force >/dev/null; asctl forget "$idr" >/dev/null
}

case_rc_menu() {
# Setup, as rc_now has it at this point: a favorite of a past conversation, rc off with the title
# "My chat" saved, its claude on and idle; the menu above the box with plugin lines around it, and
# a menu that stays open after a space; the claude log from here on.
server_up
: > "$HOME/claude-args.log"
SM=22222222-3333-4444-8555-000000000034
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SM" > "$(tnew "$SM" "$W")"
asctl fav "$SM" --name rcmenu >/dev/null || stop "a favorite for rc menus"
idr=$(jq -r --arg s "$SM" '.entries[] | select(.session_id == $s) | .id4' "$REG")
{ asctl rc "$idr" on --title "My chat" && asctl rc "$idr" off; } >/dev/null || stop "rc off for rc menus, the title My chat saved"
asctl on "$idr" >/dev/null && claude_in "rcmenu-$idr" >/dev/null || stop "a claude for rc menus"
echo "== rc now: a menu above the box, a slow dialog, a prompt not as typed (asc/rclive.py)"
pane=$(tm list-panes -t "=rcmenu-$idr:" -F '#{pane_id}')
bridge() { jq -r 'select(.name == "rcmenu-'"$idr"'") | .bridgeSessionId // ""' "$HOME"/.claude/sessions/*.json; }
screen() { tm capture-pane -p -t "$pane"; }
empty() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive; sys.exit(rclive.prompt_text(rclive.screen(sys.argv[2])) != "")' "$REPO" "$pane"; }
touch "$HOME/fake-menu-above" "$HOME/fake-plugins" "$HOME/fake-menu-on"; tm send-keys -t "$pane" x BSpace; sleep 0.5
out=$(asctl rc "$idr" on); seen 'live now' <<<"$out" && [ -n "$(bridge)" ] && empty \
	&& ok "on: the menu above the box, plugin lines around it, a menu that stays open: the entry Enter takes found, live" || bad "on: the menu above the box, plugin lines around it, a menu that stays open: the entry Enter takes found, live" "menu above, on: $out / $(screen | tail -12 | tr "\n" "|")"
nm=$(jqe ".entries[\"$idr\"].name")
out=$(asctl rename "$idr" talkx 2>&1); seen 'a command menu opened at its prompt; nothing was sent' <<<"$out" && ! seen 'line: /rename talkx' "$HOME/claude-args.log" \
	&& ok "rename: not when a menu above the box would take Enter" || bad "rename: not when a menu above the box would take Enter" "rename, menu above: $out"
rm -f "$HOME/fake-menu-on" "$HOME/fake-menu-above" "$HOME/fake-plugins"; tm send-keys -t "$pane" x BSpace; sleep 0.5
asctl rename "$idr" "$nm" >/dev/null 2>&1  # the favorite's name as before (a refused live rename still renames it)
asctl rc "$idr" on >/dev/null
touch "$HOME/fake-slow-dialog"
out=$(asctl rc "$idr" off); seen 'off now' <<<"$out" && [ -z "$(bridge)" ] && empty \
	&& ok "off: a slow dialog, its lines quoted in the transcript: waited for the dialog itself" || bad "off: a slow dialog, its lines quoted in the transcript: waited for the dialog itself" "slow dialog: $out / $(screen | tail -4)"
rm -f "$HOME/fake-slow-dialog"
n0=$(grep -c 'line: ' "$HOME/claude-args.log")
out=$(asctl rc "$idr" on --title "a@b"); seen -F "live now; claude.ai's title is its claude's own name 'rcmenu-$idr' until its next start, which sets 'a@b'" <<<"$out" && [ -n "$(bridge)" ] \
	&& [ "$(grep -c 'line: ' "$HOME/claude-args.log")" = $((n0 + 1)) ] && [ "$(grep 'line: ' "$HOME/claude-args.log" | tail -1 | sed 's/.*line: //')" = /remote-control ] \
	&& ok "a title is never typed (a@b could open a file menu): /remote-control alone, the title from its next start" || bad "a title is never typed (a@b could open a file menu): /remote-control alone, the title from its next start" "title @: $out"
asctl rc "$idr" off >/dev/null; [ -z "$(bridge)" ] || stop "rc off again for rc menus"
asctl rc "$idr" on --title "x;" >/dev/null 2>&1 && bad "a title ending with ; refused (tmux would drop it)" "a title ending with ; accepted" || ok "a title ending with ; refused (tmux would drop it)"
asctl rc "$idr" on --title "My chat" --next-start >/dev/null
touch "$HOME/fake-menu-first"
out=$(asctl rc "$idr" on); seen "not changed now: its command menu did not offer /remote-control for Enter (it offered: ❯ /remote-controller   a plugin's command); nothing was sent" <<<"$out" && [ -z "$(bridge)" ] && empty \
	&& ! seen 'remote-controller' "$HOME/claude-args.log" && ok "on: another command marked first in the menu: Enter not pressed, the prompt cleared" || bad "on: another command marked first in the menu: Enter not pressed, the prompt cleared" "menu first, on: $out"
rm -f "$HOME/fake-menu-first"
touch "$HOME/fake-mangle"
out=$(asctl rc "$idr" on); seen -F "not changed now: its prompt did not show the command as typed; nothing was sent, but its prompt now holds 'x/remote-control'; check it" <<<"$out" && [ -z "$(bridge)" ] && screen | seen 'x/remote-control' \
	&& ok "the prompt not showing the command as typed: Enter not pressed, text not ours left alone" || bad "the prompt not showing the command as typed: Enter not pressed, text not ours left alone" "mangle: $out"
rm -f "$HOME/fake-mangle"
# shellcheck disable=SC2046  # one key name per word, on purpose
tm send-keys -t "$pane" $(printf 'BSpace %.0s' $(seq 1 30)); sleep 0.5
touch "$HOME/fake-two-lines"; tm send-keys -t "$pane" x BSpace; sleep 0.5
out=$(asctl rc "$idr" on); seen "not changed now: its screen does not show claude's prompt" <<<"$out" && [ -z "$(bridge)" ] \
	&& ok "a prompt of two lines (the first empty) is not empty" || bad "a prompt of two lines (the first empty) is not empty" "two lines: $out"
rm -f "$HOME/fake-two-lines"; tm send-keys -t "$pane" x BSpace; sleep 0.5
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 4 ] && [ "$(grep -c 'line: /remote-control$' "$HOME/claude-args.log")" = 4 ] && ! seen 'message: ' "$HOME/claude-args.log" \
	&& ok "rc menus: nothing else ever reached its prompt (four /remote-control alone, besides /rename; no message)" || bad "rc menus: nothing else ever reached its prompt (four /remote-control alone, besides /rename; no message)" "lines entered: $(grep 'line: \|message: ' "$HOME/claude-args.log")"
}

case_events() {
# Setup: a favorite of a past conversation with an event of each kind: fav, a refused on (memory),
# an on past the memory gate, off, rename, mode, resurrect, rc (its last); its claude off.
server_up
SE=22222222-3333-4444-8555-000000000032
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SE" > "$(tnew "$SE" "$W")"
asctl fav "$SE" --name evx >/dev/null || stop "a favorite for the event log"
ide=$(jq -r --arg s "$SE" '.entries[] | select(.session_id == $s) | .id4' "$REG")
mem 32000000 1600000
asctl on "$ide" >/dev/null 2>&1 && stop "on refused below 20% available"
asctl on "$ide" --force-memory >/dev/null || stop "on --force-memory"
mem 32000000 16000000
{ asctl off "$ide" --force && asctl rename "$ide" evlog && asctl mode "$ide" skip && asctl resurrect "$ide" on \
	&& asctl rc "$ide" off; } >/dev/null || stop "off, rename, mode, resurrect, rc"
echo "== event log"
EV="$HOME/.local/state/agent-session-control/events.jsonl"
[ "$(stat -c %a "$EV")" = 600 ] && ok "events.jsonl mode 0600" || bad "events.jsonl mode 0600" "events.jsonl mode $(stat -c %a "$EV")"
jq -e -s 'all(.t > 0 and (.kind | type) == "string" and .by == "cli")' "$EV" >/dev/null && ok "every line is JSON with a time, a kind and who (cli)" || bad "every line is JSON with a time, a kind and who (cli)" "bad event lines"
miss=; for k in fav on off rename mode rc resurrect; do jq -e -s --arg k "$k" 'any(.kind == $k)' "$EV" >/dev/null || miss="$miss $k"; done
[ -z "$miss" ] && ok "every kind logged: fav, on, off, rename, mode, rc, resurrect" || bad "every kind logged: fav, on, off, rename, mode, rc, resurrect" "not logged:$miss"
jq -e -s --arg i "$ide" 'any(.kind == "refused" and .id4 == $i and (.text | test("^on: memory: 5.0% available")))' "$EV" >/dev/null \
	&& ok "a refused on is logged with why" || bad "a refused on is logged with why" "refused on not logged"
jq -e -s --arg i "$ide" 'any(.kind == "on" and .id4 == $i and (.text | test("past the memory gate")))' "$EV" >/dev/null \
	&& ok "an on past the memory gate says so" || bad "an on past the memory gate says so" "forced on not marked"
asctl events "$ide" | tail -1 | seen -E "^[0-9-]{10} [0-9:]{8}  cli +(off|rc|resurrect|mode|rename) +evlog-$ide " && ok "asctl events ID: its events, oldest first" || bad "asctl events ID: its events, oldest first" "asctl events: $(asctl events "$ide" | tail -2)"
ASC_BY=page asctl mode "$ide" auto >/dev/null; ASC_BY='x"y' asctl mode "$ide" auto >/dev/null
tail -2 "$EV" | jq -s -e '.[0].by == "page" and .[1].by == "cli"' >/dev/null && ok "who: ASC_BY page kept, anything else is cli" || bad "who: ASC_BY page kept, anything else is cli" "who wrong: $(tail -2 "$EV")"
# Pruned: lines past 7 days and broken lines go; past 2 MB the oldest half goes.
{ printf '{"t": 1000, "kind": "on", "by": "cli", "text": "ancient"}\nnot json\n'; cat "$EV"; } > "$EV.x" && mv "$EV.x" "$EV"
asctl mode "$ide" auto >/dev/null
! seen -e ancient -e 'not json' "$EV" && seen '"mode"' "$EV" && ok "pruned: an event past 7 days and a broken line" || bad "pruned: an event past 7 days and a broken line" "not pruned: $(head -2 "$EV")"
n=$(wc -l < "$EV")
python3 -c 'import json,sys,time; t=int(time.time()); sys.stdout.writelines(json.dumps({"t": t, "kind": "on", "by": "cli", "text": "x" * 200}) + "\n" for _ in range(11000))' >> "$EV"
asctl mode "$ide" auto >/dev/null
sz=$(stat -c %s "$EV"); [ "$sz" -le 1100000 ] && [ "$(stat -c %a "$EV")" = 600 ] && tail -1 "$EV" | seen '"mode"' && ok "pruned past 2 MB to under 1 MB, the newest kept" || bad "pruned past 2 MB to under 1 MB, the newest kept" "size not bounded: $sz"
asctl events | wc -l | seen -x 50 && ok "asctl events: the latest 50" || bad "asctl events: the latest 50" "events limit"
# A symlink in its place is not followed; the action still works.
mv "$EV" "$EV.keep"; ln -s "$T/elsewhere" "$EV"
out=$( { asctl mode "$ide" auto >/dev/null; } 2>&1 ); r=$?
[ $r = 0 ] && [ ! -e "$T/elsewhere" ] && seen 'event not logged' <<<"$out" && ok "a symlinked events.jsonl is not written through; the action goes on" || bad "a symlinked events.jsonl is not written through; the action goes on" "symlink: rc=$r $out"
rm -f "$EV"; mv "$EV.keep" "$EV"
# A FIFO in its place: refused at once, never waited on.
mv "$EV" "$EV.keep"; mkfifo "$EV"
out=$( { timeout 10 "$REPO/bin/asctl" mode "$ide" auto >/dev/null; } 2>&1 ); r=$?
[ $r = 0 ] && seen 'not a regular file' <<<"$out" && ok "a FIFO as events.jsonl: refused at once, the action goes on" || bad "a FIFO as events.jsonl: refused at once, the action goes on" "FIFO: rc=$r $out"
rm -f "$EV"; mv "$EV.keep" "$EV"
# One event per off; a refusal of any action is logged, an error after a change as failed.
c0=$(jq -s '[.[] | select(.kind == "off")] | length' "$EV"); asctl off "$ide" >/dev/null
[ "$(jq -s '[.[] | select(.kind == "off")] | length' "$EV")" = $((c0 + 1)) ] && ok "one off, one off event" || bad "one off, one off event" "off events: $c0 then $(jq -s '[.[] | select(.kind == "off")] | length' "$EV")"
tm new-session -d -s "taken-$ide" -- sleep 300
asctl rename "$ide" taken >/dev/null 2>&1
tail -1 "$EV" | jq -e --arg i "$ide" '.kind == "refused" and .id4 == $i and (.text | startswith("rename: tmux session"))' >/dev/null && ok "a refused rename is logged" || bad "a refused rename is logged" "refused rename: $(tail -1 "$EV")"
tm kill-session -t "=taken-$ide"
asctl on 9999 >/dev/null 2>&1; tail -1 "$EV" | jq -e '.kind == "refused" and (.text | startswith("on 9999: no favorite"))' >/dev/null && ok "an action on an unknown id: refused, logged" || bad "an action on an unknown id: refused, logged" "unknown id: $(tail -1 "$EV")"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, events
e = {"id4": "0000", "tmux": "x-0000"}
try:
    with cli.refusals(e, "on"): raise cli.ActionFailed("half done")
except cli.ActionFailed: pass
r = events.read(limit=1)[0]; assert r["kind"] == "failed" and r["text"] == "on: half done", r' "$REPO" && ok "an error after a change is logged as failed" || bad "an error after a change is logged as failed" "failed kind"
# Odd lines never break a read: a far-future or NaN time, a list as who, a lone surrogate.
printf '%s\n' '{"t": 1e20, "kind": "on", "by": "cli"}' '{"t": NaN, "kind": "on"}' '{"t": 5, "kind": "on", "by": []}' >> "$EV"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import events
events.log("mode", {"id4": "0000", "tmux": "s\udce9-0000"}, "folder /tmp/\udce9 \u202e!")
r = events.read(limit=1)[0]; assert r["tmux"] == "s -0000" and r["text"] == "folder /tmp/   !", r
assert events.read(limit=0) == [] and events.read(limit=-1) == []
assert events._plausible(5) and not any(map(events._plausible, (True, float("inf"), float("nan"), "5")))' "$REPO" \
	&& ok "a lone surrogate and bidi controls become spaces; limit 0 is none; a time is a finite number" || bad "a lone surrogate and bidi controls become spaces; limit 0 is none; a time is a finite number" "surrogate, limit or time"
asctl events >/dev/null && ok "asctl events reads past odd lines" || bad "asctl events reads past odd lines" "asctl events broke on odd lines"
# What is kept: a favorite's last 200 however old, anything else 7 days; an id's events from
# before its forget belong to an earlier favorite. A state folder of its own.
python3 -I - "$REPO" "$T/evd" <<'PY' && ok "kept: a favorite's last 200 however old; others 7 days; before a forget is an earlier favorite's" || bad "kept: a favorite's last 200 however old; others 7 days; before a forget is an earlier favorite's" "event keeping"
import json, os, sys, time
sys.path.insert(0, sys.argv[1]); from asc import events, registry
d = sys.argv[2]; os.makedirs(d, mode=0o700)
reg = lambda ids, dd=d: registry.save({"version": 1, "entries": {i: {"id4": i, "tmux": "x-" + i} for i in ids}}, dd)
reg(["1111", "2222", "6666"])
now, old = int(time.time()), int(time.time()) - 30 * 86400
line = lambda t, i, k="on", x="": json.dumps({"t": t, "kind": k, "by": "cli", "text": x, **({"id4": i, "tmux": "x-" + i} if i else {})}) + "\n"
texts = lambda dd=d: [json.loads(l)["text"] for l in open(events.path(dd))]
numbered = lambda: [x for x in texts() if x[:1] in "ns" and x[1:].isdigit()]  # 6666's
with open(events.path(d), "w") as f:
    f.write(line(old, "2222", x="old of a favorite") + line(old, "3333", x="old of no favorite") + line(old, None, x="old machine")
            + line(old, "1111", x="earlier life") + line(old + 1, "1111", "forget") + line(old + 2, "1111", x="this life, old")
            + line(now, "3333", x="new of no favorite") + line(now, "1111", x="this life, new")
            + "".join(line(now, "6666", x=f"n{i}") for i in range(300)))
events.log("mode", {"id4": "2222", "tmux": "x-2222"}, "now", d=d)
t = texts()
many = numbered()
assert len(many) == 200 and many[-1] == "n299" and many[0] == "n100", (len(many), many[0])
assert {"old of a favorite", "this life, old", "this life, new", "new of no favorite"} <= set(t), t[:6]
assert not {"old of no favorite", "old machine", "earlier life"} & set(t), t[:6]
assert t[-1] == "now" and oct(os.stat(events.path(d)).st_mode & 0o777) == "0o600"
# under 200 + KEEP_SLACK, nothing to drop: not rewritten (same inode); at 250 it is cut back to 200
ino = os.stat(events.path(d)).st_ino
with open(events.path(d), "a") as f:
    f.write("".join(line(now, "6666", x=f"s{i}") for i in range(49)))
events.log("mode", {"id4": "2222", "tmux": "x-2222"}, "again", d=d)
assert os.stat(events.path(d)).st_ino == ino and len(numbered()) == 249
events.log("on", {"id4": "6666", "tmux": "x-6666"}, "s49", d=d)
assert os.stat(events.path(d)).st_ino != ino and len(numbered()) == 200
# read: an id's events back to its last forget only, at most 200, parsed once
with open(events.path(d), "a") as f:
    f.write(line(now, "2222", "forget") + line(now, "2222", "fav", "a new favorite with the old id"))
assert [r["kind"] for r in events.read("2222", d=d)] == ["fav"], events.read("2222", d=d)
assert [r["text"] for r in events.read("1111", d=d)] == ["this life, new", "this life, old"]
assert len(events.read("6666", d=d)) == 200 and len(events.read("6666", limit=3, d=d)) == 3
# a registry that does not read: no favorite's event dropped for its age
with open(events.path(d), "a") as f:
    f.write(line(old, "4444", x="old, registry broken"))
open(os.path.join(d, "registry.json"), "w").write("{")
with open(events.path(d), "r+") as f:
    body = f.read(); f.seek(0); f.write(line(old, None, x="old first") + body)
events.log("mode", None, "with a broken registry", d=d)
assert "old, registry broken" in texts() and "old first" not in texts(), texts()[:3]
# nothing old at all: a favorite far over 200 is still cut (the size alone sets off a look)
d2 = d + "2"; os.makedirs(d2, mode=0o700); reg(["5555"], d2)
open(events.path(d2), "w").write("".join(line(now, "5555", x=f"m{i}") for i in range(300)))
events.log("mode", {"id4": "5555", "tmux": "x-5555"}, "last", d=d2)
got = texts(d2)
assert len(got) == 200 and got[-1] == "last" and got[0] == "m101", (len(got), got[0])
# past 2 MB: halved, other events first, then evenly: a quiet favorite keeps its history
d3 = d + "3"; os.makedirs(d3, mode=0o700); reg([f"{i:04d}" for i in range(60)] + ["7777"], d3)
pad = "x" * 300
with open(events.path(d3), "w") as f:
    f.write(line(now - 9, "7777", x="quiet"))
    f.write("".join(line(now, None, x=pad) for i in range(3000)))
    f.write("".join(line(now, f"{i % 60:04d}", x=pad) for i in range(60 * 200)))
assert os.path.getsize(events.path(d3)) > events.MAX_BYTES
events.log("mode", {"id4": "0001", "tmux": "x-0001"}, "big", d=d3)
got = texts(d3)
assert os.path.getsize(events.path(d3)) <= events.MAX_BYTES // 2 and "quiet" in got and got[-1] == "big", (os.path.getsize(events.path(d3)), got[:2])
PY
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import events
assert events._clean("a\x1b[31mb\nc\x7f") == "a [31mb c "
try: events.log("nonsense")
except ValueError: pass
else: raise SystemExit(1)' "$REPO" && ok "event text: control characters become spaces; an unknown kind is a bug" || bad "event text: control characters become spaces; an unknown kind is a bug" "event text not cleaned"
# A conversation's length, counted on by the watcher (asc/past.py): only what was added.
python3 -I - "$REPO" "$T/lend" <<'PY' && ok "lengths: counted on from where the last count stopped; a replaced, shrunk or symlinked transcript handled" || bad "lengths: counted on from where the last count stopped; a replaced, shrunk or symlinked transcript handled" "conversation lengths"
import json, os, sys
sys.path.insert(0, sys.argv[1]); from asc import past
d = sys.argv[2]; home = os.path.join(d, "home"); os.makedirs(os.path.join(home, ".claude", "projects", "p"))
a, b, c = (f"{n}" * 8 + "-1111-4111-8111-" + f"{n}" * 12 for n in "abc")
p = lambda sid: os.path.join(home, ".claude", "projects", "p", sid + ".jsonl")
open(p(a), "w").write("x\n" * 3)
past.update_lengths([a, b, None, "not-an-id"], d, home)
L = past.lengths(d)
assert L == {a: {"lines": 3, "bytes": 6}}, L
assert oct(os.stat(os.path.join(d, past.LENGTHS)).st_mode & 0o777) == "0o600"
with open(p(a), "a") as f:
    f.write("yy\nzz")  # a last line not ended yet
st = json.load(open(os.path.join(d, past.LENGTHS)))
st[a]["lines"] = 100  # only what was added is read: the old count stays
json.dump(st, open(os.path.join(d, past.LENGTHS), "w"))
past.update_lengths([a], d, home)
assert past.lengths(d)[a] == {"lines": 101, "bytes": 11}, past.lengths(d)
os.replace(p(a), p(a) + ".old"); open(p(a), "w").write("1\n2\n")  # replaced: counted again
past.update_lengths([a], d, home)
assert past.lengths(d)[a] == {"lines": 2, "bytes": 4}, past.lengths(d)
open(p(a), "w").write("1\n")  # shrunk in place: counted again
past.update_lengths([a], d, home)
assert past.lengths(d)[a] == {"lines": 1, "bytes": 2}, past.lengths(d)
open(p(b), "w").write("l\n" * 1000)
past.update_lengths([a, b], d, home, budget=500)  # a large first count goes on over runs, not shown until done
assert b not in past.lengths(d) and json.load(open(os.path.join(d, past.LENGTHS)))[b]["size"] < 2000
for _ in range(10):
    past.update_lengths([a, b], d, home, budget=500)
assert past.lengths(d)[b] == {"lines": 1000, "bytes": 2000}, past.lengths(d)
os.makedirs(os.path.join(home, ".claude", "projects", "a"))  # a folder move left an old copy (sorted first): the newer one counts
q = os.path.join(home, ".claude", "projects", "a", a + ".jsonl"); open(q, "w").write("o\n" * 7); os.utime(q, (1, 1))
past.update_lengths([a], d, home)
assert past.lengths(d)[a]["lines"] == 1, past.lengths(d)
os.symlink(p(a), p(c))
past.update_lengths([a, c], d, home)
L = past.lengths(d)
assert set(L) == {a}, L  # b no longer asked for: dropped; c a symlink: not read
open(os.path.join(d, past.LENGTHS), "w").write("[1")
assert past.lengths(d) == {}
past.update_lengths([a], d, home)
assert past.lengths(d)[a]["lines"] == 1
PY
}

# The setup of the rc_slow cases, each with a conversation of its own (SL): a favorite of it (ids),
# on, its claude (cs, in pane spane) idle with an empty prompt, rc off; the claude log from here
# on. And the helpers on that claude.
#   slow_setup <SL>
# shellcheck disable=SC2329  # helpers run only through poll
slow_setup() {
server_up
: > "$HOME/claude-args.log"
SL=$1
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SL" > "$(tnew "$SL" "$W")"
asctl fav "$SL" --name slow >/dev/null || stop "a favorite for a slow claude"
ids=$(jq -r --arg s "$SL" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl on "$ids" >/dev/null && cs=$(claude_in "slow-$ids") || stop "a claude for a slow prompt"
spane=$(tm list-panes -t "=slow-$ids:" -F '#{pane_id}')
slow_bridge() { jq -r 'select(.name == "slow-'"$ids"'") | .bridgeSessionId // ""' "$HOME"/.claude/sessions/*.json; }
slow_prompt() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive; print(rclive.prompt_text(rclive.screen(sys.argv[2])))' "$REPO" "$spane"; }
slow_empty() { [ -z "$(slow_prompt)" ]; }
# its prompt emptied and its screen still for 0.5 s: every BSpace drawn (an empty prompt alone can
# come while the rest still redraw, and asctl then sees a half-drawn screen)
slow_clear() { tm send-keys -t "$spane" -N 40 BSpace; poll 10 slow_quiet || stop "the slow claude's prompt emptied"; }
slow_quiet() { local a; a=$(tm capture-pane -p -t "$spane"); sleep 0.5; [ "$a" = "$(tm capture-pane -p -t "$spane")" ] && slow_empty; }
lines() { grep -c 'line: ' "$HOME/claude-args.log"; }
# take_back of the command, called at once; the stall flag removed 4.5 s after it starts (when
# take_back has waited for the prompt to stop changing and sent its BSpaces)
take_back_held() {
	python3 -I -c 'import sys, os, threading; sys.path.insert(0, sys.argv[1]); from asc import rclive
threading.Timer(4.5, os.remove, [sys.argv[4]]).start()
print(rclive.take_back(sys.argv[2], sys.argv[3], lambda: None))' "$REPO" "$spane" "/remote-control" "$HOME/fake-echo-stall"
}
attached() { [ "$(tm list-clients -t "=slow-$ids" -F x | wc -l)" = 1 ]; }
poll 5 slow_empty || stop "an empty prompt in the slow claude"
}

case_rc_slow() {
slow_setup 22222222-3333-4444-8555-000000000031
echo "== rc now, a slow claude: what is typed drawn late (a busy host)"
# settled() on prompts set by hand: what it holds to its timeout and what it takes once quiet
st=$(python3 -I - "$REPO" <<'EOF'
import sys, time; sys.path.insert(0, sys.argv[1]); from asc import rclive as r
r.screen = lambda pane: None
def took(shown):
    r.prompt_text = lambda scr: shown
    t0 = time.monotonic(); r.settled("%0", quiet=0.2, timeout=2, step=0.05, typed="/remote-control x")
    return time.monotonic() - t0
print("taken" if took("/remote-control x") < 1 and took("hello") < 1 else "-")
print("held" if took("/remote-con") >= 1.9 and took("") >= 1.9 else "-")
EOF
)
grep -qx taken <<<"$st" && ok "settled: all of what was typed, or other text, is taken once it stops changing" || bad "settled: all of what was typed, or other text, is taken once it stops changing" "settled: $st"
grep -qx held <<<"$st" && ok "settled: a start of what was typed, or none of it yet, waits on to its timeout" || bad "settled: a start of what was typed, or none of it yet, waits on to its timeout" "settled: $st"
# drawing stops after 4 characters for 4.5 s: longer than asctl waits for the command to show
# (2 s) and then for its prompt to stop changing (1.5 s); a start of it shown, the rest is on its
# way, and asctl waits on (up to 10 s from when it began to wait, 2 s after typing)
echo "5 4.5" > "$HOME/fake-echo-stall"
out=$(asctl rc "$ids" on --title "Slow chat"); seen 'live now' <<<"$out" && [ -n "$(slow_bridge)" ] && seen -x "pid=[0-9]* line: /remote-control" "$HOME/claude-args.log" && slow_empty \
	&& ok "rc on, a slow claude: waited until its prompt stopped changing, then live" || bad "rc on, a slow claude: waited until its prompt stopped changing, then live" "slow on: $out / $(tm capture-pane -p -t "$spane" | tail -4 | tr "\n" "|")"
rm -f "$HOME/fake-echo-stall"; asctl rc "$ids" off --next-start >/dev/null; slow_clear
# taken back while 4 characters are drawn, the rest held: the whole command is removed
n0=$(lines); echo "5 hold" > "$HOME/fake-echo-stall"; tm send-keys -t "$spane" -l "/remote-control"
out=$(take_back_held); sleep 0.5
[ "$out" = "nothing was sent" ] && slow_empty && [ "$(lines)" = "$n0" ] \
	&& ok "take back, a slow claude: the whole command removed once its prompt stopped changing" || bad "take back, a slow claude: the whole command removed once its prompt stopped changing" "slow take back: $out / $(slow_prompt)"
rm -f "$HOME/fake-echo-stall"; slow_clear
asctl off "$ids" --force >/dev/null; asctl forget "$ids" >/dev/null
}

case_rc_slow_seen() {
# Setup: as rc_slow leaves it: rc off, its prompt empty, the lines typed so far (n0)
slow_setup 22222222-3333-4444-8555-000000000036
echo "== rc now, a slow claude: a command shown late taken back, or someone at its session"
n0=$(lines)
# taken back while nothing of it is drawn yet: removed too, once it shows
echo "1 hold" > "$HOME/fake-echo-stall"; tm send-keys -t "$spane" -l "/remote-control"
out=$(take_back_held); sleep 2  # it shows once the flag is gone, then its BSpaces
[ "$out" = "nothing was sent" ] && slow_empty && [ "$(lines)" = "$n0" ] \
	&& ok "take back, nothing drawn yet: removed as it shows" || bad "take back, nothing drawn yet: removed as it shows" "none drawn: $out / $(slow_prompt)"
rm -f "$HOME/fake-echo-stall"; slow_clear
# someone at its tmux session (a client attached, a key from it just now): nothing typed
out=$(asctl rc "$ids" off); seen 'off now\|not live already' <<<"$out" || stop "rc off in the slow claude" "$out / $(tm capture-pane -p -t "$spane" | tail -8 | tr "\n" "|")"
n0=$(lines)  # that off typed one
mkfifo "$T/slow-keys"
TERM=xterm script -qfc "tmux -L $ASC_TMUX_SOCKET -f /dev/null attach -t =slow-$ids" /dev/null < "$T/slow-keys" >/dev/null 2>&1 & ks=$!
exec {kfd}>"$T/slow-keys"  # the client's keyboard, held by the suite itself (no process to leave behind)
poll 5 attached || stop "a client attached to the slow claude's session"
printf 'x\177' >&"$kfd"; poll 5 slow_empty || stop "the client's keys reached the slow claude"
# its message ends there: nothing typed and taken back (asctl looks before typing, not only after)
out=$(asctl rc "$ids" on --title "Slow chat"); seen -x '.*; not changed now: someone typed in its tmux session just now' <<<"$out" && [ "$(lines)" = "$n0" ] && slow_empty \
	&& ok "rc on: not when someone at its tmux session typed just now" || bad "rc on: not when someone at its tmux session typed just now" "client typed: $out / $(slow_prompt)"
exec {kfd}>&-; kill "$ks" 2>/dev/null; wait "$ks" 2>/dev/null; poll_gone 5 attached || stop "the client gone"; rm -f "$T/slow-keys"
asctl off "$ids" --force >/dev/null; asctl forget "$ids" >/dev/null
}

case_rc_slow_typed() {
# Setup: as rc_slow_seen leaves it: rc off, its prompt empty, the lines typed so far (n0)
slow_setup 22222222-3333-4444-8555-000000000037
n0=$(lines)
echo "== rc now, a slow claude: someone typed while asctl typed; a dialog redrawn late"
# someone typed while asctl typed (tmux reports a client key after the first look): no Enter,
# and what is in its prompt left alone (their keys may be among it)
out=$(python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import rclive, tmuxctl
n = []
tmuxctl.client_activity = lambda session: [int(time.time())] if n.append(1) or len(n) > 1 else []
s = {"pid": int(sys.argv[3]), "pane": {"pane_id": sys.argv[2], "session": sys.argv[4]}}
print(rclive.enter(s, rclive.CMD, lambda scr, before: None))' "$REPO" "$spane" "$cs" "slow-$ids")
sleep 0.5
[ "$out" = "someone typed in its tmux session just now; nothing was sent, but what asctl typed is left in its prompt (someone typed there too); check it" ] \
	&& [ "$(slow_prompt)" = "/remote-control" ] && [ "$(lines)" = "$n0" ] \
	&& ok "someone typed while asctl typed: no Enter, its prompt left as it is" || bad "someone typed while asctl typed: no Enter, its prompt left as it is" "typed meanwhile: $out / $(slow_prompt)"
slow_clear
# its dialog redrawn late after each arrow key (a busy host): each Up seen to take effect before
# the next, so Enter takes Disconnect
out=$(asctl rc "$ids" on --title "Slow chat"); seen 'live now' <<<"$out" || stop "rc on in the slow claude, for its dialog" "$out"
touch "$HOME/fake-slow-keys"
out=$(asctl rc "$ids" off); rm -f "$HOME/fake-slow-keys"
seen 'off now' <<<"$out" && [ -z "$(slow_bridge)" ] \
	&& ok "rc off, a dialog redrawn late: Disconnect chosen, one Up at a time" || bad "rc off, a dialog redrawn late: Disconnect chosen, one Up at a time" "slow dialog: $out / $(tm capture-pane -p -t "$spane" | tail -6 | tr "\n" "|")"
asctl off "$ids" --force >/dev/null; asctl forget "$ids" >/dev/null
}

case_rc_left() {
slow_setup 22222222-3333-4444-8555-000000000040
n0=$(lines)
echo "== rc now: a claude that goes busy as asctl types, its BSpaces taken late"
# not idle any more from two looks: a session file unreadable once is no change; the second said
st=$(python3 -I - "$REPO" <<'EOF'
import sys; sys.path.insert(0, sys.argv[1]); from asc import rclive as r
def looks(*seq):
    it = iter(seq)
    r.status = lambda pid: next(it)
    return r.left_idle(1, gap=0)
print("once" if looks(None, "idle") is None and looks("busy", "idle") is None and looks("idle") is None else "-")
print("said" if looks("busy", "busy") == "claude did not stay idle (its status: busy)"
      and looks(None, None) == "claude did not stay idle (its session file could not be read)" else "-")
EOF
)
grep -qx once <<<"$st" && ok "not idle any more: two looks, a session file unreadable once is no change" || bad "not idle any more: two looks, a session file unreadable once is no change" "left_idle: $st"
grep -qx said <<<"$st" && ok "not idle any more: the reason says what the second look showed" || bad "not idle any more: the reason says what the second look showed" "left_idle said: $st"
# the claude goes busy once text is in its prompt, and takes the first BSpace 5 s late (longer than
# the 2 s, then 1.5 s quiet, take_back waited before): nothing sent, its prompt emptied
touch "$HOME/fake-busy-typed"; echo 5 > "$HOME/fake-bspace-late"; flagged
out=$(asctl rc "$ids" on --title "Slow chat")
rm -f "$HOME/fake-busy-typed" "$HOME/fake-bspace-late"
seen 'not changed now: claude did not stay idle (its status: busy); nothing was sent$' <<<"$out" && slow_empty && [ -z "$(slow_bridge)" ] && [ "$(lines)" = "$n0" ] \
	&& ok "went busy as asctl typed, its BSpaces taken late: nothing sent, nothing left in its prompt" || bad "went busy as asctl typed, its BSpaces taken late: nothing sent, nothing left in its prompt" "busy typed: $out / $(slow_prompt)"
asctl off "$ids" --force >/dev/null; asctl forget "$ids" >/dev/null
}

# The setup of the new_name cases, each with a conversation of its own (SID2): as "exact names,
# trust prompt, rename, mode" left it, a favorite of a past conversation (id2), off, named chat, in
# a trusted folder.
#   name_setup <SID2>
name_setup() {
server_up
SID2=$1
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SID2" > "$(tnew "$SID2" "$W")"
asctl fav "$SID2" --name chat >/dev/null || stop "a favorite for a new name"
id2=$(jq -r --arg s "$SID2" '.entries[] | select(.session_id == $s) | .id4' "$REG")
}
sname() { jq -r .name "$HOME/.claude/sessions/$1.json"; }

case_new_name() {
# The claude log from here on (restart_name's last check reads it too): main's rc start typed a
# /rename, and this case's first check says none was typed.
: > "$HOME/claude-args.log"
name_setup 22222222-3333-4444-8555-000000000007
echo "== a new name for a running claude: /rename when idle"
asctl on "$id2" >/dev/null
c1=$(claude_in "chat-$id2") && ok "a new name: claude up after on" || bad "a new name: claude up after on" "no claude in chat-$id2"
touch "$HOME/fake-busy"; flagged
out=$(asctl rename "$id2" talk 2>&1)
seen "renamed to talk-$id2; claude's own name not changed now: claude is busy" <<<"$out" && [ "$(sname "$c1")" = "chat-$id2" ] && ! seen 'line: /rename' "$HOME/claude-args.log" \
	&& ok "rename while claude works: the favorite renamed, nothing typed" || bad "rename while claude works: the favorite renamed, nothing typed" "rename while busy: $out"
rm -f "$HOME/fake-busy"; flagged
out=$(asctl rename "$id2" talk 2>&1)
seen -F "renamed to talk-$id2, claude too; no claude.ai title (its remote control is off)" <<<"$out" && [ "$(claude_in "talk-$id2")" = "$c1" ] && [ "$(sname "$c1")" = "talk-$id2" ] && seen "line: /rename talk-$id2" "$HOME/claude-args.log" \
	&& ok "rename of an idle claude: /rename typed, the same claude takes the name" || bad "rename of an idle claude: /rename typed, the same claude takes the name" "live rename: $out / $(sname "$c1")"
touch "$HOME/fake-menu-on"
out=$(asctl rename "$id2" talk3 2>&1)
seen 'not changed now: a command menu opened at its prompt; nothing was sent' <<<"$out" && [ "$(sname "$c1")" = "talk-$id2" ] && ok "rename: not when a menu would take Enter" || bad "rename: not when a menu would take Enter" "rename with a menu: $out"
rm -f "$HOME/fake-menu-on"
touch "$HOME/fake-no-rename"
out=$(asctl rename "$id2" talk4 2>&1)
seen "not changed now: typed, but claude did not record the new name" <<<"$out" && ok "rename: typed but not taken by claude: said so" || bad "rename: typed but not taken by claude: said so" "rename not taken: $out"
rm -f "$HOME/fake-no-rename"
asctl off "$id2" --force >/dev/null
}

case_restart_name() {
# Setup: as new_name has it at this point: its favorite on, renamed talk, its claude (c1) idle.
name_setup 22222222-3333-4444-8555-00000000003b
asctl on "$id2" >/dev/null && c1=$(claude_in "chat-$id2") || stop "a claude for a restart"
asctl rename "$id2" talk >/dev/null && [ "$(sname "$c1")" = "talk-$id2" ] || stop "the claude renamed talk"
echo "== a new name for a running claude: a restart"
touch "$HOME/fake-task"; flagged
out=$(asctl rename "$id2" talk2 --restart 2>&1)
seen 'not restarted now: busy: .* runs a command' <<<"$out" && [ "$(claude_in "talk2-$id2")" = "$c1" ] && ok "rename --restart: not while claude runs a command (a background one too)" || bad "rename --restart: not while claude runs a command (a background one too)" "restart with a command running: $out"
asctl off "$id2" >/dev/null 2>&1 && bad "off refused while claude runs a command" "off went ahead while claude runs a command" || ok "off refused while claude runs a command"
rm -f "$HOME/fake-task"; flagged
AG="$(dirname "$(tfile "$SID2")")/$SID2/subagents"; mkdir -p "$AG"
printf '{"type":"user","message":{"role":"user","content":"go"}}\n' > "$AG/agent-a1.jsonl"
out=$(errof restart "$id2"); seen 'runs a subagent' <<<"$out" && ok "restart: not while a subagent runs" || bad "restart: not while a subagent runs" "restart with a subagent: $out"
printf '{"type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[]}}\n' >> "$AG/agent-a1.jsonl"
printf '{"type":"user","message":{"role":"user","content":"go"}}\n' > "$AG/agent-a2.jsonl"; echo '{"finished":true}' > "$AG/agent-a2.meta.json"
printf '{"type":"user","message":{"role":"user","content":"go"}}\n' > "$AG/agent-a3.jsonl"; touch -d '20 minutes ago' "$AG/agent-a3.jsonl"
asctl rc "$id2" on --next-start >/dev/null
out=$(asctl restart "$id2" 2>&1)
c2=$(claude_in "talk2-$id2") && [ "$c2" != "$c1" ] && [ "$(jqe ".entries[\"$id2\"].session_id")" = "$SID2" ] \
	&& lastargs | seen -- "--resume $SID2 --name talk2-$id2 .*--remote-control talk2-$id2" \
	&& ok "restart: a new claude on the same conversation, with the new name and rc title (finished, ended or old subagents do not hold it)" || bad "restart: a new claude on the same conversation, with the new name and rc title (finished, ended or old subagents do not hold it)" "restart: $out / $(lastargs)"
grep "pid=$c2 " "$HOME/claude-args.log" | seen "line: /rename talk2-$id2" && ok "a start with rc sends its name to claude.ai (/rename, once rc is up)" || bad "a start with rc sends its name to claude.ai (/rename, once rc is up)" "no /rename after an rc start: $(grep "pid=$c2 " "$HOME/claude-args.log")"
out=$(asctl rename "$id2" chat --restart 2>&1)
c3=$(claude_in "chat-$id2") && [ "$c3" != "$c2" ] && lastargs | seen -- "--name chat-$id2" && ok "rename --restart of an idle claude: restarted with the new name" || bad "rename --restart of an idle claude: restarted with the new name" "rename --restart: $out"
touch "$HOME/fake-wait"; flagged
out=$(errof restart "$id2"); seen 'its claude is waiting' <<<"$out" && [ "$(claude_in "chat-$id2")" = "$c3" ] && ok "restart: not while claude waits (a question or dialog would be lost)" || bad "restart: not while claude waits (a question or dialog would be lost)" "restart while waiting: $out"
rm -f "$HOME/fake-wait" "${AG:?}"/*
asctl rc "$id2" off --next-start >/dev/null; asctl off "$id2" --force >/dev/null
asctl restart "$id2" >/dev/null 2>&1 && bad "restart: refused when it is off" "restart of an off favorite went ahead" || ok "restart: refused when it is off"
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 0 ] && ok "new names: nothing but /rename ever reached a prompt" || bad "new names: nothing but /rename ever reached a prompt" "lines entered: $(grep 'line: ' "$HOME/claude-args.log")"
}

# The setup of the outside cases, each with a conversation of its own (OS): the tmux server kept
# up with no session (the case closes its only one), Claude Code's version binary (as "a
# background job" made it), the event log's path, a favorite of the conversation (ido, named
# outer) off with rc on at its next start, and a claude that ends on SIGTERM, as the real one
# does, for a terminal outside tmux (outer_tty [hold]: one that ignores SIGTERM; its pid tp).
#   outside_setup <OS>
# shellcheck disable=SC2329  # helpers run only through poll
outside_setup() {
server_up
[ -e "$T/versions/2.1.316" ] || { mkdir -p "$T/versions"; cp "$(command -v bash)" "$T/versions/2.1.316"; }
EVF="$HOME/.local/state/agent-session-control/events.jsonl"
OS=$1
tm new-session -d -s outer -c "$W" -- "$ASC_CLAUDE" --session-id "$OS"
po=$(claude_in outer) || stop "a claude in outer"
# its first message written: a transcript, so a start takes the conversation up (--resume)
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$OS" > "$(tnew "$OS" "$W")"
asctl fav "$po" --name outer >/dev/null; ido=$(jq -r --arg s "$OS" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl off "$ido" >/dev/null; asctl rc "$ido" on --next-start >/dev/null
# $1: anything: it ignores SIGTERM
printf '%s\n' '[ -n "${1:-}" ] && trap "" TERM || trap '"'"'kill $! 2>/dev/null; exit 143'"'"' TERM' 'sleep 300 & wait; wait' > "$T/outside.sh"
outer_up() { tp=$(pgrep -P "$sc" | head -1); [ -n "$tp" ] && [ "$(cat /proc/"$tp"/comm 2>/dev/null)" = claude ]; }
outer_tty() { script -qfc "exec -a claude '$FAKE_BASH' '$T/outside.sh' ${1:-}" /dev/null >/dev/null 2>&1 & sc=$!; poll 3 outer_up || return 1; }
}

case_outside() {
outside_setup eeeeeeee-0000-4000-8000-000000000001
echo "== a claude outside its tmux session: where it runs, restart into tmux, its name owed to claude.ai"
outer_tty || stop "a claude in a terminal outside tmux"
sfile "$tp" "$OS" "$(start_of "$tp")" ',"kind":"interactive","status":"busy"'
asctl list | seen "outer-$ido *on (outside" && ok "outside: its favorite is on, outside its tmux session" || bad "outside: its favorite is on, outside its tmux session" "outside list: $(asctl list | grep outer)"
o=$(errof off "$ido")
seen "runs outside its tmux session 'outer-$ido', in a terminal outside tmux (script, pts/[0-9]*);" <<<"$o" && seen "asctl restart $ido moves it" <<<"$o" && kill -0 "$tp" \
	&& ok "off refused: where it runs named (the program and its terminal), and how to move it in" || bad "off refused: where it runs named (the program and its terminal), and how to move it in" "outside off: $o"
o=$(errof restart "$ido")
seen "busy: its claude is working (its claude runs in a terminal outside tmux" <<<"$o" && kill -0 "$tp" && ok "restart refused while it works" || bad "restart refused while it works" "outside restart busy: $o"
sfile "$tp" "$OS" "$(start_of "$tp")" ',"kind":"interactive","status":"idle"'
tm new-session -d -s "outer-$ido" -- sleep 300
o=$(errof restart "$ido"); tm kill-session -t "=outer-$ido"
seen "is up without it, where claude cannot start again (no exit record names its pane .*): close that session first$" <<<"$o" && kill -0 "$tp" && ok "restart refused: its tmux session is up without it (nothing ended)" || bad "restart refused: its tmux session is up without it (nothing ended)" "outside restart, session up: $o"
asctl restart "$ido" >/dev/null 2>&1; r=$?
pn=$(claude_in "outer-$ido") && [ $r = 0 ] && ! kill -0 "$tp" 2>/dev/null && seen "^pid=$pn .*--resume $OS" "$HOME/claude-args.log" \
	&& ok "restart: the idle claude outside ended, and started in its tmux session on the same conversation" || bad "restart: the idle claude outside ended, and started in its tmux session on the same conversation" "outside restart: rc $r tp $tp pn $pn"
jq -s -c --arg i "$ido" '[.[] | select(.id4 == $i and .kind == "off")] | last | .text' "$EVF" | seen "in a terminal outside tmux (script, pts/[0-9]*) ended, to start again in its tmux session" \
	&& ok "restart: its off event says where it ran" || bad "restart: its off event says where it ran" "outside off event: $(tail -3 "$EVF")"
o=$(errof restart "$ido" --outside); seen "runs in 'outer-$ido', not outside it: nothing to move in" <<<"$o" && [ "$(claude_in "outer-$ido")" = "$pn" ] \
	&& ok "restart --outside (the page's): refused for a claude in its tmux session" || bad "restart --outside (the page's): refused for a claude in its tmux session" "restart --outside in tmux: $o"
seen "pid=$pn line: /rename outer-$ido" "$HOME/claude-args.log" && [ "$(jq -r --arg i "$ido" '.entries[$i].rename_pending' "$REG")" = null ] \
	&& ok "restart with rc: its name sent to claude.ai at the start (a resumed claude.ai session keeps its old title)" || bad "restart with rc: its name sent to claude.ai at the start (a resumed claude.ai session keeps its old title)" "title at start: $(jq -c --arg i "$ido" '.entries[$i]' "$REG")"
asctl off "$ido" >/dev/null; touch "$HOME/fake-busy"
o=$(asctl on "$ido" 2>&1)
pb=$(claude_in "outer-$ido") && seen "its name not sent to claude.ai: claude is busy" <<<"$o" && [ "$(jq -r --arg i "$ido" '.entries[$i] | "\(.rename_pending) \(.rename_title)"' "$REG")" = "outer-$ido true" ] \
	&& ok "a start that cannot send its name to claude.ai (claude busy): owed to it, though claude has the name" || bad "a start that cannot send its name to claude.ai (claude busy): owed to it, though claude has the name" "title owed: $o / $(jq -c --arg i "$ido" '.entries[$i]' "$REG")"
rm -f "$HOME/fake-busy"; flagged
# the watcher's step for it alone (a whole watcher run here would start the watcher tests' state early)
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli, registry, watch
e = registry.find(registry.load(), sys.argv[2])
with registry.entry_lock(e["id4"]):
    watch._pending_rename({"rename_tries": {}}, e, cli.live_in(e))' "$REPO" "$ido"
seen "pid=$pb line: /rename outer-$ido" "$HOME/claude-args.log" && [ "$(jq -r --arg i "$ido" '.entries[$i] | "\(.rename_pending) \(.rename_title)"' "$REG")" = "null null" ] \
	&& [ "$(last rename | jq -r .text)" = "claude took the name outer-$ido now that it is idle, its claude.ai title too" ] \
	&& ok "the watcher sends it once claude is idle (/rename, though claude has the name), and it is no longer owed" || bad "the watcher sends it once claude is idle (/rename, though claude has the name), and it is no longer owed" "title sent: $(jq -c --arg i "$ido" '.entries[$i]' "$REG")"
kill "$sc" 2>/dev/null; asctl off "$ido" >/dev/null; asctl forget "$ido" >/dev/null
}

case_outside_hold() {
# Setup: as outside leaves its favorite: off
outside_setup eeeeeeee-0000-4000-8000-000000000002
echo "== a claude outside its tmux session that does not end on SIGTERM"
outer_tty hold || stop "a claude outside tmux that ignores SIGTERM"
sfile "$tp" "$OS" "$(start_of "$tp")" ',"kind":"interactive","status":"idle"'
o=$(errof restart "$ido")
seen "still runs 15 s later; nothing was started" <<<"$o" && ! tm has-session -t "=outer-$ido" 2>/dev/null && ok "restart: a claude that does not end on SIGTERM: nothing started" || bad "restart: a claude that does not end on SIGTERM: nothing started" "outside restart, no end: $o"
kill -KILL "$tp" "$sc" 2>/dev/null; wait "$sc" 2>/dev/null; rm -f "$HOME/.claude/sessions/$tp.json"
asctl forget "$ido" >/dev/null
}

case_outside_bg() {
# Setup: as outside_hold leaves its favorite: off
outside_setup eeeeeeee-0000-4000-8000-000000000003
echo "== a claude outside its tmux session: off and restart of a background session"
( exec -a claude "$T/versions/2.1.316" "$T/outside.sh" ) >/dev/null 2>&1 & bp=$!; sleep 0.3
sfile "$bp" "$OS" "$(start_of "$bp")" ',"kind":"bg","jobId":"eeee0001","status":"busy"'
o=$(errof off "$ido")
seen "busy: its claude is working (its claude runs as a Claude Code background session (job eeee0001))" <<<"$o" && kill -0 "$bp" && ok "off of a background session refused while it works" || bad "off of a background session refused while it works" "bg off busy: $o"
sfile "$bp" "$OS" "$(start_of "$bp")" ',"kind":"bg","jobId":"eeee0001","status":"idle"'; touch "$HOME/fake-stop-fails"
o=$(errof off "$ido"); rm -f "$HOME/fake-stop-fails"
seen "claude stop eeee0001: Could not reach the daemon" <<<"$o" && kill -0 "$bp" && ok "off: claude stop failing is said, and the session still runs" || bad "off: claude stop failing is said, and the session still runs" "bg off, stop fails: $o"
o=$(asctl off "$ido" 2>&1); r=$?
[ $r = 0 ] && seen "its background session stopped; the conversation is kept" <<<"$o" && ! kill -0 "$bp" 2>/dev/null && seen "args=stop eeee0001" "$HOME/claude-args.log" \
	&& [ "$(jq -r --arg i "$ido" '.entries[$i].want_on' "$REG")" = false ] && ok "off of an idle background session: claude stop ends it, it is marked off" || bad "off of an idle background session: claude stop ends it, it is marked off" "bg off: rc $r $o"
tail -1 "$EVF" | seen "its background session (job eeee0001) stopped with claude stop" && ok "off of a background session: logged" || bad "off of a background session: logged" "bg off event: $(tail -1 "$EVF")"
( exec -a claude "$T/versions/2.1.316" "$T/outside.sh" ) >/dev/null 2>&1 & bp=$!; sleep 0.3
sfile "$bp" "$OS" "$(start_of "$bp")" ',"kind":"bg","jobId":"eeee0001","status":"idle"'
asctl restart "$ido" >/dev/null 2>&1; r=$?
pn=$(claude_in "outer-$ido") && [ $r = 0 ] && ! kill -0 "$bp" 2>/dev/null && [ "$(grep -c "args=stop eeee0001" "$HOME/claude-args.log")" = 3 ] \
	&& ok "restart of a background session: claude stop, then started in its tmux session" || bad "restart of a background session: claude stop, then started in its tmux session" "bg restart: rc $r pn $pn"
asctl off "$ido" >/dev/null; asctl forget "$ido" >/dev/null
[ "$(grep 'line: ' "$HOME/claude-args.log" | grep -vc 'line: /rename ')" = 0 ] && ok "outside: nothing but /rename ever reached a prompt" || bad "outside: nothing but /rename ever reached a prompt" "lines entered: $(grep 'line: ' "$HOME/claude-args.log")"
}

# A favorite rcp on in its tmux session (started by asctl), with a transcript (so a start resumes it): its session id
# CS, its id idc, its claude pc; copy NAME starts another claude on the same conversation in tmux
# session NAME (outside its own), its pid in cp.
#   copies_setup <CS>
copies_setup() {
server_up
CS=$1
tm new-session -d -s rcp0 -c "$W" -- "$ASC_CLAUDE" --session-id "$CS"
pc=$(claude_in rcp0) || stop "a claude in rcp0"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$CS" > "$(tnew "$CS" "$W")"
asctl fav "$pc" --name rcp >/dev/null || stop "a favorite of the claude in rcp0"
idc=$(jq -r --arg s "$CS" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl off "$idc" >/dev/null; asctl on "$idc" >/dev/null  # its claude asctl's (asctl-wrap: its pane stays when it ends)
pc=$(claude_in "rcp-$idc") || stop "its claude in rcp-<id>, started by asctl"
}
copy() { tm new-session -d -s "$1" -c "$W" -- "$ASC_CLAUDE" --resume "$CS"; cp=$(claude_in "$1") || stop "a copy of its conversation in another tmux session"; }
holders() { "$REPO/bin/asctl" live | awk -v s="$CS" '$2 == s' | wc -l; }

case_restart_copies() {
copies_setup eeeeeeee-0000-4000-8000-0000000000c1
echo "== restart of a Duplicate: every copy of its conversation ended, one started in its tmux session"
copy cp1; p1=$cp
touch "$HOME/fake-busy"; flagged
o=$(errof restart "$idc")
seen "^asctl: busy: claude $pc in its tmux session rcp-$idc: claude is working; claude $p1 in tmux session cp1: its claude is working; nothing was done$" <<<"$o" \
	&& kill -0 "$pc" && kill -0 "$p1" && ok "a Duplicate with copies working: refused, each named (pid, where, why), none ended" || bad "a Duplicate with copies working: refused, each named (pid, where, why), none ended" "busy: $o"
rm -f "$HOME/fake-busy"; flagged
o=$(errof restart "$idc" --outside)
seen "two or more claudes hold its conversation: asctl restart without --outside ends them all" <<<"$o" && kill -0 "$p1" \
	&& ok "restart --outside of a Duplicate: refused, none ended" || bad "restart --outside of a Duplicate: refused, none ended" "outside dup: $o"
o=$(errof restart "$idc" --expect ended)
seen "it changed since the page showed it: now two or more claudes hold its conversation; nothing was done" <<<"$o" && kill -0 "$pc" && kill -0 "$p1" \
	&& ok "restart --expect: another state now: refused, none ended" || bad "restart --expect: another state now: refused, none ended" "expect: $o"
o=$(asctl restart "$idc" --expect duplicate 2>&1); r=$?
pn=$(claude_in "rcp-$idc") && [ $r = 0 ] && ! runs "$pc" && ! runs "$p1" && [ "$(holders)" = 1 ] && seen "^pid=$pn .*--resume $CS" "$HOME/claude-args.log" \
	&& ok "a Duplicate (one copy in its tmux session, one outside): both ended, one started in its tmux session (--resume)" || bad "a Duplicate (one copy in its tmux session, one outside): both ended, one started in its tmux session (--resume)" "dup restart: rc $r $o / holders $(holders)"
[ "$(jq -r --arg i "$idc" '.entries[$i].want_on' "$REG")" = true ] && seen "claude $p1 in tmux session cp1 ended, to start again in its tmux session" "$SD/events.jsonl" \
	&& ok "a Duplicate restarted: marked on, the copy outside logged as ended where it ran" || bad "a Duplicate restarted: marked on, the copy outside logged as ended where it ran" "dup events: $(tail -4 "$SD/events.jsonl")"
asctl off "$idc" >/dev/null; copy cp2; p2=$cp; copy cp3; p3=$cp
o=$(asctl restart "$idc" 2>&1); r=$?
pn=$(claude_in "rcp-$idc") && [ $r = 0 ] && ! runs "$p2" && ! runs "$p3" && [ "$(holders)" = 1 ] \
	&& ok "a Duplicate of two copies outside, none in its tmux session: both ended, one started there" || bad "a Duplicate of two copies outside, none in its tmux session: both ended, one started there" "two outside: rc $r $o / holders $(holders)"
# (before the copy that does not end: that one waits 15 s)
# one copy outside while its tmux session is up without its claude: claude again in that pane
pane=$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}'); kill -KILL "$pn"
# shellcheck disable=SC2329  # called by poll
gone_pn() { ! kill -0 "$pn" 2>/dev/null; }
poll 5 gone_pn || stop "its claude ended"
copy cp5; p5=$cp
o=$(asctl restart "$idc" 2>&1); r=$?
pn=$(claude_in "rcp-$idc") && [ $r = 0 ] && ! runs "$p5" && [ "$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}')" = "$pane" ] \
	&& ok "a claude outside, its tmux session up without it: ended, claude again in that session's pane" || bad "a claude outside, its tmux session up without it: ended, claude again in that session's pane" "outside + ended: rc $r $o"
# a copy that does not end on SIGTERM: what ended before it is said; the one in its tmux session is left
copy cp4; p4=$cp
printf '%s\n' 'trap "" TERM' 'sleep 300 & wait; wait' > "$T/hold.sh"
( exec -a claude "$FAKE_BASH" "$T/hold.sh" ) >/dev/null 2>&1 & ph=$!; sleep 0.3
sfile "$ph" "$CS" "$(start_of "$ph")" ',"kind":"interactive","status":"idle"'
o=$(errof restart "$idc")
seen "^asctl: claude $p4 in tmux session cp4 ended; then claude $ph in a process outside tmux, with no terminal.* still runs 15 s later; nothing was started$" <<<"$o" \
	&& ! runs "$p4" && [ "$(claude_now "rcp-$idc")" = "$pn" ] && last failed | seen "restart: claude $p4 in tmux session cp4 ended; then" \
	&& ok "a copy that does not end: stopped there, what ended said and logged as failed, its claude in tmux left running" || bad "a copy that does not end: stopped there, what ended said and logged as failed, its claude in tmux left running" "hold: $o / $(last failed)"
kill -KILL "$ph" 2>/dev/null; wait "$ph" 2>/dev/null; rm -f "$HOME/.claude/sessions/$ph.json"
asctl off "$idc" >/dev/null; asctl forget "$idc" >/dev/null
}

case_restart_ended() {
copies_setup eeeeeeee-0000-4000-8000-0000000000c2
echo "== restart of a claude that ended with its tmux session up: claude again in its pane"
pane=$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}')
kill -INT "$pc"
# shellcheck disable=SC2329  # called by poll
nended0() { asctl list | seen -E "^$idc  rcp-$idc +tmux up, claude ended \(0\)"; }
poll 5 nended0 || stop "its claude ended with exit 0, its tmux session up"
o=$(errof on "$idc"); seen "tmux session 'rcp-$idc' already exists" <<<"$o" && ok "on of a claude that ended (exit 0), its tmux session up: refused, as before" || bad "on of a claude that ended (exit 0), its tmux session up: refused, as before" "on: $o"
o=$(errof restart "$idc" --expect outside)
seen "it changed since the page showed it: now claude ended, its tmux session up; nothing was done" <<<"$o" && ok "restart --expect outside of one that ended: refused" || bad "restart --expect outside of one that ended: refused" "expect: $o"
o=$(errof restart "$idc" --outside); seen "no claude of it runs outside 'rcp-$idc'" <<<"$o" && ! claude_now "rcp-$idc" >/dev/null 2>&1 \
	&& ok "restart --outside of one that ended: refused, nothing started" || bad "restart --outside of one that ended: refused, nothing started" "outside: $o"
tm split-window -t "$pane"
o=$(errof restart "$idc"); seen "claude cannot start again in tmux session 'rcp-$idc': its tmux session has 2 panes; nothing was done (Off closes that session, then On starts it)" <<<"$o" \
	&& ok "restart refused: its tmux session has two panes" || bad "restart refused: its tmux session has two panes" "two panes: $o"
tm kill-pane -t "$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}' | grep -vxF "$pane")"
tm copy-mode -t "$pane"
o=$(errof restart "$idc"); seen -xF "asctl: claude cannot start again in tmux session 'rcp-$idc': its pane is in copy mode (someone is reading it); nothing was done (Off closes that session, then On starts it)" <<<"$o" && ok "restart refused: its pane in copy mode" || bad "restart refused: its pane in copy mode" "copy mode: $o"
tm send-keys -t "$pane" -X cancel
mv "$SD/exit/$idc" "$T/exit-$idc"
o=$(errof restart "$idc"); seen "no exit record names its pane (its claude was not started there by asctl)" <<<"$o" && ok "restart refused: no exit record names its pane" || bad "restart refused: no exit record names its pane" "no record: $o"
mv "$T/exit-$idc" "$SD/exit/$idc"
mem 32000000 1000000
o=$(errof restart "$idc"); seen "^asctl: memory: .* (asctl restart $idc --force-memory starts it anyway)$" <<<"$o" && ! claude_now "rcp-$idc" >/dev/null 2>&1 \
	&& ok "restart past memory: refused, the command that forces it named" || bad "restart past memory: refused, the command that forces it named" "memory: $o"
o=$(asctl restart "$idc" --expect ended --force-memory 2>&1); r=$?
mem 32000000 16000000
pn=$(claude_in "rcp-$idc") && [ $r = 0 ] && [ "$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}')" = "$pane" ] && seen "^pid=$pn .*--resume $CS" "$HOME/claude-args.log" \
	&& last on | seen "past the memory gate" && last restart | seen "restarted: rcp-$idc (same conversation)" \
	&& ok "restart of one that ended (exit 0): claude again in the same pane, on the same conversation (forced past memory)" || bad "restart of one that ended (exit 0): claude again in the same pane, on the same conversation (forced past memory)" "ended restart: rc $r $o"
kill -KILL "$pn"
# shellcheck disable=SC2329  # called by poll
gone_pn() { ! kill -0 "$pn" 2>/dev/null; }
poll 5 gone_pn || stop "its claude killed"
# shellcheck disable=SC2329  # called by poll
nended9() { asctl list | seen -E "^$idc  rcp-$idc +ended by a signal \(137\), tmux up"; }
poll 5 nended9 || stop "its claude ended by a signal"
o=$(asctl restart "$idc" --expect ended 2>&1); r=$?
pn=$(claude_in "rcp-$idc") && [ $r = 0 ] && [ "$(tm list-panes -t "=rcp-$idc:" -F '#{pane_id}')" = "$pane" ] \
	&& ok "restart of one ended by a signal (137): claude again in the same pane" || bad "restart of one ended by a signal (137): claude again in the same pane" "137 restart: rc $r $o"
kill -INT "$pn"; poll 5 nended0 || stop "its claude ended again"
o=$(asctl off "$idc" 2>&1); r=$?
[ $r = 0 ] && ! tm has-session -t "=rcp-$idc" 2>/dev/null && [ "$(jq -r --arg i "$idc" '.entries[$i].want_on' "$REG")" = false ] \
	&& ok "off of one that ended: its tmux session closed, marked off (the page's power button there)" || bad "off of one that ended: its tmux session closed, marked off (the page's power button there)" "off: rc $r $o"
asctl forget "$idc" >/dev/null
}

case_watcher_memory() {
# Setup: two favorites, off, as main leaves them: one holding SID2, one whose conversation has no
# transcript (its length counted).
server_up
SID2=22222222-3333-4444-8555-000000000022 NT=22222222-3333-4444-8555-000000000023
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SID2" > "$(tnew "$SID2" "$W")"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$NT" > "$(tnew "$NT" "$W")"
asctl fav "$SID2" --name held >/dev/null || stop "a favorite holding SID2"
asctl fav "$NT" --name nolen >/dev/null || stop "a favorite with no transcript"
rm -f "$(tfile "$NT")"
echo "== watcher: memory samples, conversation lengths"
# memory.steady() and memory.evidence(), and live.busy_reason(), on values set by hand
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import memory
b = memory.boot_id(); S = lambda t, p=50, **k: dict({"t": t, "boot": b, "avail_pct": p, "oom_kill": 0, "psi_full_us": 0, "pswpin": 0, "pswpout": 0}, **k)
full = [S(1000 + 30 * i) for i in range(12)]          # 1000 .. 1330
assert memory.steady(full, now=1340) == "", memory.steady(full, now=1340)
assert "gap" in memory.steady([S(1100), S(1200), S(1215), S(1320)], now=1330)   # 1215 -> 1320
assert "no recent" in memory.steady(full, now=1500)
assert memory.steady(full[8:], now=1340) == "memory: watched for under 2 min"   # from 1240 only
assert memory.steady(full[:9] + [S(1270, 19)] + full[10:], now=1340) == "memory: down to 19% available in the last 2 min (a start needs 20% steady)"
assert memory.steady(full[:6] + [S(1180, 19)] + full[6:], now=1340) == ""   # before the last 2 min
assert memory.steady([S(t, boot="old") for t in range(1000, 1340, 30)], now=1340)
ten = [S(1300 + 10 * i) for i in range(5)]           # 1300 .. 1340, as asctl boot samples
assert memory.steady(ten, now=1340, span=30) == "" and memory.steady(ten[2:], now=1340, span=30) == "memory: watched for under 30 s"
assert memory.steady(ten[:2] + [S(1320, 19)] + ten[3:], now=1340, span=30) == "memory: down to 19% available in the last 30 s (a start needs 20% steady)"
ev = [S(1000), S(1030, oom_kill=1)]
assert memory.evidence(ev, 1010) == (True, "1 OOM kill(s)"), memory.evidence(ev, 1010)
assert memory.evidence([S(1000), S(1030, psi_full_us=200000)], 1010)[1] == "stalled on memory 0.2 s"
assert memory.evidence([S(1000), S(1030, pswpin=3000)], 1010)[1] == "11 MB swapped"
assert memory.evidence([S(1000, 12), S(1030)], 1010)[1] == "12% available"
assert memory.evidence([S(1000), S(1030, psi_full_us=50000, pswpin=100)], 1010)[0] is False
assert memory.evidence([S(1000), S(1200, oom_kill=1)], 1010)[0] is None   # too far apart
assert memory.evidence([S(1000)], 1010)[0] is None and memory.evidence([S(1020)], 1010)[0] is None
assert memory.evidence([S(1000), S(1010, oom_kill=1)], 1010)[0] is None   # same second: not after
assert memory.evidence([S(1000), S(1010, oom_kill=1), S(1040, oom_kill=1)], 1010) == (True, "1 OOM kill(s)")
assert memory._ok(S(1)) and not memory._ok(S(1, oom_kill="3")) and not memory._ok(S(1, p=float("nan"))) and not memory._ok(S(1, p=True))' "$REPO" \
	&& ok "steady and evidence: gaps, a dip, another boot, each kind of pressure, samples too far apart" || bad "steady and evidence: gaps, a dip, another boot, each kind of pressure, samples too far apart" "steady/evidence rules"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import live, tmuxctl
tmuxctl.panes = lambda *a, **k: None
assert live.busy_reason("x", []) == "tmux did not list its panes"' "$REPO" && ok "busy: tmux not answering counts as busy" || bad "busy: tmux not answering counts as busy" "tmux failure read as not busy"
watch && jq -e 'length == 1 and .[0].avail_pct == 50 and .[0].oom_kill == 0 and (.[0].boot | length) > 0' "$SD/memory.json" >/dev/null \
	&& [ "$(stat -c %a "$SD/memory.json" "$SD/watch.json" | sort -u)" = 600 ] && ok "watch: a memory sample kept, its files 0600" || bad "watch: a memory sample kept, its files 0600" "watch: no sample: $(cat "$SD/memory.json")"
jq -e --argjson n "$(date +%s)" '.at <= $n and .at > $n - 60' "$SD/watch.json" >/dev/null && ok "watch: when its run began, for the dashboard" || bad "watch: when its run began, for the dashboard" "watch.json at: $(cat "$SD/watch.json")"
flock "$SD/watch.lock" sleep 2 & fl=$!; sleep 0.3
watch; [ "$(jq length "$SD/memory.json")" = 1 ] && ok "watch: a run while another holds the lock does nothing" || bad "watch: a run while another holds the lock does nothing" "watch ran twice at once"
wait $fl
# The length of a favorite's conversation: one with no transcript yet gets one of 4 lines.
lsid=$(jq -r '[.entries[].session_id] | .[]' "$REG" | while read -r x; do compgen -G "$HOME/.claude/projects/*/$x.jsonl" >/dev/null || { echo "$x"; break; }; done)
mkdir -p "$HOME/.claude/projects/-len"; printf 'a\nb\nc\nd\n' > "$HOME/.claude/projects/-len/$lsid.jsonl"
watch; jq -e --arg s "$lsid" '.[$s].lines == 4 and .[$s].size == 8' "$SD/lengths.json" >/dev/null && [ "$(stat -c %a "$SD/lengths.json")" = 600 ] \
	&& ok "watch: a favorite's conversation length counted (lengths.json, 0600)" || bad "watch: a favorite's conversation length counted (lengths.json, 0600)" "watch lengths ($lsid): $(cat "$SD/lengths.json" 2>&1)"
rm -f "$HOME/.claude/projects/-len/$lsid.jsonl"
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import memory, registry
s = memory.sample(); now = int(time.time())
registry.write_private(registry.state_dir() + "/memory.json", [dict(s, t=now - 400), dict(s, t=now - 250), dict(s, boot="old"), dict(s, t=now + 99)])' "$REPO"
watch; jq -e 'length == 2 and .[1].t - .[0].t >= 250 and .[1].t - .[0].t < 270' "$SD/memory.json" >/dev/null && ok "watch: samples kept 5 min, this boot's only, none from the future" || bad "watch: samples kept 5 min, this boot's only, none from the future" "samples kept: $(jq -c '[.[] | [.t, .boot]]' "$SD/memory.json")"
for _ in $(seq 1 125); do watch; done
[ "$(jq length "$SD/memory.json")" = 120 ] && ok "watch: at most 120 samples" || bad "watch: at most 120 samples" "samples kept: $(jq length "$SD/memory.json")"
}

case_watcher_follow() {
# Setup: a favorite, off, holding a session of its own (SH: "not followed: a session id another
# favorite holds"), as watcher_memory's are.
server_up
SH=22222222-3333-4444-8555-000000000038
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SH" > "$(tnew "$SH" "$W")"
asctl fav "$SH" --name heldb >/dev/null || stop "a favorite holding SH"
echo "== watcher: memory warnings, following, a pending rename, duplicates"
m0=$(evn memory); asctl start-limit 70 >/dev/null; mem 32000000 3200000; watch; watch
[ "$(evn memory)" = $((m0 + 1)) ] && last memory | jq -r .text | seen -x 'memory low: 10.0% available (under 15%); starts wait for 30%' \
	&& ok "memory under 15%: one warning, not one per run; it names what starts wait for (the start limit 70: 30% available)" \
	|| bad "memory under 15%: one warning, not one per run; it names what starts wait for (the start limit 70: 30% available)" "memory warning: $(evn memory) $(last memory)"
asctl start-limit default >/dev/null
mem 32000000 4900000; watch; [ "$(evn memory)" = $((m0 + 1)) ] && ok "15.3%: still warned (back only 1 point over)" || bad "15.3%: still warned (back only 1 point over)" "memory warning flaps"
mem 32000000 16000000; watch; last memory | seen 'memory back: 50.0% available' && ok "memory back: logged once" || bad "memory back: logged once" "memory back: $(last memory)"
# A favorite started by asctl in its own session
WS=eeeeeeee-0000-4000-8000-00000000000a
tm new-session -d -s w -c "$W" -- "$ASC_CLAUDE" --session-id "$WS"
pw=$(claude_in w) || stop "a claude in w"
asctl fav "$pw" --name wat >/dev/null; idw=$(jq -r '.entries[] | select(.name == "wat") | .id4' "$REG")
asctl off "$idw" >/dev/null; asctl on "$idw" >/dev/null
pw=$(claude_in "wat-$idw") && ok "watcher: claude up in wat-<id> after on" || bad "watcher: claude up in wat-<id> after on" "no claude in wat-$idw"
watch; [ "$(jq ".entries[\"$idw\"].rss_kb" "$REG")" -gt 0 ] && ok "watch: the favorite's memory kept as rss_kb" || bad "watch: the favorite's memory kept as rss_kb" "rss_kb: $(jq ".entries[\"$idw\"].rss_kb" "$REG")"
WS2=eeeeeeee-0000-4000-8000-00000000000b
echo "$WS2" > "$HOME/fake-branch-$WS"; sleep 0.8; watch
jq -e --arg i "$idw" --arg a "$WS" --arg b "$WS2" '.entries[$i] | .session_id == $b and .lineage[0] == $a' "$REG" >/dev/null && last followed | seen "now holds session $WS2" \
	&& ok "followed: a new session id in its own pane (a branch), the old one in lineage" || bad "followed: a new session id in its own pane (a branch), the old one in lineage" "branch not followed: $(jq -c ".entries[\"$idw\"] | {session_id, lineage}" "$REG")"
echo "$SH" > "$HOME/fake-branch-$WS2"; sleep 0.8; f0=$(evn followed); watch
[ "$(jq -r ".entries[\"$idw\"].session_id" "$REG")" = "$WS2" ] && [ "$(evn followed)" = "$f0" ] && ok "not followed: a session id another favorite holds" || bad "not followed: a session id another favorite holds" "followed into another favorite's session"
echo "$WS2" > "$HOME/fake-branch-$SH"; sleep 0.8
mkdir -p "$T/moved"; echo "$T/moved" > "$HOME/fake-cd-$WS2"; sleep 0.8; watch
[ "$(jq -r ".entries[\"$idw\"].cwd" "$REG")" = "$T/moved" ] && last followed | seen "moved to $T/moved" && ok "followed: a new folder (/cd)" || bad "followed: a new folder (/cd)" "cd not followed: $(jq -r ".entries[\"$idw\"].cwd" "$REG")"
echo /nonexistent > "$HOME/fake-cd-$WS2"; sleep 0.8; watch
[ "$(jq -r ".entries[\"$idw\"].cwd" "$REG")" = "$T/moved" ] && ok "not followed: a folder that does not exist" || bad "not followed: a folder that does not exist" "followed a missing folder"
rm -f "$HOME/fake-cd-$WS2"
touch "$HOME/fake-busy"; flagged
asctl rename "$idw" wat2 | seen 'The watcher sends it once claude is idle' && [ "$(jq -r ".entries[\"$idw\"].rename_pending" "$REG")" = "wat2-$idw" ] \
	&& ok "rename while busy: pending" || bad "rename while busy: pending" "rename pending: $(jq -r ".entries[\"$idw\"].rename_pending" "$REG")"
watch; watch; watch; watch; [ "$(jq -r .name "$HOME/.claude/sessions/$pw.json")" = "wat-$idw" ] && [ "$(jq -r ".entries[\"$idw\"].rename_pending" "$REG")" = "wat2-$idw" ] \
	&& ok "watch: nothing typed while claude works, however long (the rename stays pending)" || bad "watch: nothing typed while claude works, however long (the rename stays pending)" "renamed while busy, or pending dropped"
rm -f "$HOME/fake-busy"; flagged; watch
[ "$(jq -r .name "$HOME/.claude/sessions/$pw.json")" = "wat2-$idw" ] && [ "$(jq -r ".entries[\"$idw\"].rename_pending" "$REG")" = null ] && last rename | seen "took the name wat2-$idw" \
	&& ok "watch: the pending rename sent once idle, then cleared" || bad "watch: the pending rename sent once idle, then cleared" "pending rename: $(jq -r .name "$HOME/.claude/sessions/$pw.json")"
tm new-session -d -s twin -c "$W" -- "$ASC_CLAUDE" --resume "$WS2"
claude_in twin >/dev/null || stop "a claude in twin"
d0=$(evn duplicate); watch; watch
[ "$(evn duplicate)" = $((d0 + 1)) ] && last duplicate | jq -e --arg i "$idw" '.id4 == $i and (.text | test("2 live claudes"))' >/dev/null \
	&& ok "duplicate: logged once, on its favorite" || bad "duplicate: logged once, on its favorite" "duplicate: $(evn duplicate) $(last duplicate)"
[ "$(jq -r ".entries[\"$idw\"].session_id" "$REG")" = "$WS2" ] && ok "a duplicate is never followed or touched" || bad "a duplicate is never followed or touched" "duplicate changed the entry"
tm kill-session -t =twin
# Its favorite off: no later case meets its claude.
asctl off "$idw" --force >/dev/null
}

# The setup of the watcher_ended cases, each with sessions of its own (WS2, OT): a favorite (idw)
# on, its claude (pw) started by asctl in wat2-<id> on session WS2, its folder followed to
# $T/moved (trusted), the watcher run since (a memory sample from before an end); and a second favorite,
# off ("the others go on").
#   ended_setup <WS2> <OT>
# shellcheck disable=SC2329  # helpers run only through poll
ended_setup() {
server_up
WS2=$1 OT=$2
tm new-session -d -s wend -c "$W" -- "$ASC_CLAUDE" --session-id "$WS2"
pw=$(claude_in wend) || stop "a claude in wend"
# its first message written: a transcript, so a start takes the conversation up (--resume)
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$WS2" > "$(tnew "$WS2" "$W")"
asctl fav "$pw" --name wat2 >/dev/null || stop "a favorite of the claude in wend"
idw=$(jq -r --arg s "$WS2" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl off "$idw" >/dev/null; asctl on "$idw" >/dev/null
pw=$(claude_in "wat2-$idw") || stop "a claude in wat2-<id> after on"
mkdir -p "$T/moved"; echo "$T/moved" > "$HOME/fake-cd-$WS2"
moved_in() { watch; [ "$(jq -r ".entries[\"$idw\"].cwd" "$REG")" = "$T/moved" ]; }
poll 5 moved_in || stop "wat2-<id> followed to its folder"
rm -f "$HOME/fake-cd-$WS2"
printf '%s\n' "$T/moved" >> "$HOME/fake-trusted"  # its folder trusted: a start answers no prompt
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$OT" > "$(tnew "$OT" "$W")"
asctl fav "$OT" --name wother >/dev/null || stop "a second favorite for the watcher"
}
# One more OOM kill seen: the counter only grows, as the kernel's does (from the cases before too)
bump() { local k; k=$(awk '$1 == "oom_kill" {print $2}' "$T/vmstat"); vm 0 0 0 $((k + 1)); }
ended() { last ended | jq -r .text; }
# A watcher_ended case's favorite as the case before it left it: auto-restart on, its size known,
# its last restart by the watcher at <when> (epoch s), memory steady.
#   ended_as_before <when>
ended_as_before() {
asctl auto-restart on >/dev/null || stop "auto-restart on"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(rss_kb=400000, auto_restarted=int(sys.argv[3]))' "$REPO" "$idw" "$1" || stop "its size and last restart"
seed
}

case_watcher_ended() {
ended_setup eeeeeeee-0000-4000-8000-0000000000e2 eeeeeeee-0000-4000-8000-0000000000e3
echo "== watcher: a claude that ended with its tmux session up"
asctl events "$idw" >/dev/null
# the evidence needs a sample from a second before the end (whole seconds): the last one, from
# the watch above, may be of the same second as the kill
sleep 1.1; kill -TERM "$pw"; sleep 1.2; watch
ended | seen '^claude ended, exit 143 (a signal), its tmux session up; .*not started again: auto-restart is off' && ok "ended by SIGTERM: logged, auto-restart off by default" || bad "ended by SIGTERM: logged, auto-restart off by default" "ended: $(ended)"
e0=$(evn ended); watch; [ "$(evn ended)" = "$e0" ] && ok "an end is logged once" || bad "an end is logged once" "logged again"
asctl auto-restart on | seen 'auto-restart on' && [ "$(jq -r .settings.auto_restart "$REG")" = true ] && ok "auto-restart on" || bad "auto-restart on" "auto-restart on failed"
watch; last waiting | jq -r .text | seen 'no memory pressure seen' && ok "no memory pressure seen: not started, said once" || bad "no memory pressure seen: not started, said once" "waiting: $(last waiting)"
w0=$(evn waiting); watch; [ "$(evn waiting)" = "$w0" ] && ok "waiting said once" || bad "waiting said once" "waiting repeated"
asctl off "$idw" --force >/dev/null; asctl on "$idw" >/dev/null
pw=$(claude_in "wat2-$idw") && ok "auto-restart: claude up after on" || bad "auto-restart: claude up after on" "no claude in wat2-$idw"
seed; watch; bump; kill -TERM "$pw"; sleep 1.2; watch
pn=$(claude_in "wat2-$idw") && [ "$pn" != "$pw" ] && last restarted | jq -r .text | seen 'started again after exit 143 (1 OOM kill' && [ "$(jq ".entries[\"$idw\"].auto_restarted > 0" "$REG")" = true ] \
	&& ok "restarted: ended by a signal, an OOM kill seen, memory steady" || bad "restarted: ended by a signal, an OOM kill seen, memory steady" "not restarted: $(ended) / $(last waiting) / $(last restarted)"
last on | jq -e '.by == "watch"' >/dev/null && ok "its on is by watch" || bad "its on is by watch" "on by: $(last on)"
pw=$pn; bump; watch; kill -TERM "$pw"; sleep 1.2; bump; watch
ended | seen 'started again under 10 min ago' && ok "not again within 10 min" || bad "not again within 10 min" "10 min: $(ended)"
# a kill loop: its last restart 11 min ago, the one before 25 min before that (within the hour): 30 min
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(auto_restarted=int(time.time()) - 660, auto_restarted_prev=int(time.time()) - 2160)' "$REPO" "$idw"
watch; last waiting | jq -r .text | seen -F 'started again under 30 min ago, the second time within an hour (it keeps being killed)' && ! claude_now "wat2-$idw" >/dev/null 2>&1 \
	&& ok "two restarts within an hour: the next waits 30 min, said so" || bad "two restarts within an hour: the next waits 30 min, said so" "loop: $(last waiting)"
# the rule itself at each edge (watch.restart_wait: last, prev, now)
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import watch as w
N = 10 ** 6
ten = lambda r: "under 10 min" in r
thirty = lambda r: "under 30 min" in r and "it keeps being killed" in r
assert w.restart_wait(0, 0, N) == ""                                   # never restarted
assert ten(w.restart_wait(N - 599, 0, N)) and w.restart_wait(N - 600, 0, N) == ""   # 10 min, to the second
assert ten(w.restart_wait(N + 599, 0, N)) and w.restart_wait(N + 600, 0, N) == ""   # a clock that ran ahead
assert thirty(w.restart_wait(N - 600, N - 600 - 3599, N))              # the one before 59:59 earlier: a loop
assert w.restart_wait(N - 600, N - 600 - 3600, N) == ""                # an hour earlier: not one
assert thirty(w.restart_wait(N - 1799, N - 2399, N)) and w.restart_wait(N - 1800, N - 2400, N) == ""   # 30 min, to the second
assert ten(w.restart_wait(N - 300, N - 900, N))                        # a loop under 10 min: 10 said first
assert thirty(w.restart_wait(N - 600, N - 600, N))                     # the same second twice: a loop
assert w.restart_wait(N - 600, N - 500, N) == "" and w.restart_wait(1, N - 50, N) == ""   # the one before after it (a stamp set by hand): no loop
assert w.restart_wait(N - 600, 0, N) == ""                             # none before' "$REPO" \
	&& ok "restart gap: 10 min, 30 after two within an hour, each to the second; a clock ahead; stamps out of order" \
	|| bad "restart gap: 10 min, 30 after two within an hour, each to the second; a clock ahead; stamps out of order" "restart_wait"
python3 -I -c 'import sys, json; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
tm send-keys -t "=wat2-$idw:" 'sleep 300' Enter; sleep 0.8; seed; watch
last waiting | jq -r .text | seen "its pane's shell runs something" && ! claude_now "wat2-$idw" >/dev/null 2>&1 && ok "its pane runs something: not started" || bad "its pane runs something: not started" "busy pane: $(last waiting)"
tm send-keys -t "=wat2-$idw:" C-c; sleep 0.5; mem 32000000 4800000; watch
last waiting | jq -r .text | seen 'memory: ' && ok "memory short: waiting" || bad "memory short: waiting" "memory gate: $(last waiting)"
mem 32000000 16000000; watch
last waiting | jq -r .text | seen 'memory: down to 15.0% available in the last 2 min' && ok "after a dip, waits for 2 min steady" || bad "after a dip, waits for 2 min steady" "steady: $(last waiting)"
rk() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["rss_kb"] = int(sys.argv[3])' "$REPO" "$idw" "$1"; }
rk 13000000; seed; watch
last waiting | jq -r .text | seen 'would leave' && ! claude_now "wat2-$idw" >/dev/null 2>&1 && ok "steady, but no room for its size: waiting" || bad "steady, but no room for its size: waiting" "room check: $(last waiting)"
rk 400000
seed; bump; watch; pn=$(claude_in "wat2-$idw") && ok "steady again: started" || bad "steady again: started" "not started when steady: $(last waiting)"
# An end with no sample after it yet: told by the next run, not taken as "no pressure". (The end is
# 3 s ahead in whole seconds, as samples are: the next sample over 4 s later is surely after it.)
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
pw=$pn; seed; bump; watch; kill -TERM "$pw"; sleep 1.2
printf '143 %s %s %s\n' "$(( $(date +%s) + 3 ))" "$(cat /proc/sys/kernel/random/boot_id)" "$(tm display -p -t "=wat2-$idw:" '#{pane_pid}')" > "$SD/exit/$idw"; watch
ended | seen 'no memory samples around that time' && ok "an end with no sample after it yet: said so, not taken as no pressure" || bad "an end with no sample after it yet: said so, not taken as no pressure" "no sample after: $(ended)"
bump; sleep 4.2; watch; pn=$(claude_in "wat2-$idw") && last restarted | seen '1 OOM kill' && ok "no sample after the end yet: asked again next run, then started" || bad "no sample after the end yet: asked again next run, then started" "evidence not asked again: $(jq -s -c '.[-4:] | map([.kind, .text])' "$SD/events.jsonl") / $(cat "$SD/exit/$idw" 2>&1) / $(jq -c '[.[-3:][] | [.t, .oom_kill]]' "$SD/memory.json")"
# its favorite off, auto-restart off: as the next cases start
asctl off "$idw" --force >/dev/null; asctl auto-restart off >/dev/null
}

case_watcher_reasons() {
# Setup: as watcher_ended leaves its favorite: just started again by the watcher.
ended_setup eeeeeeee-0000-4000-8000-0000000000f2 eeeeeeee-0000-4000-8000-0000000000f3
ended_as_before "$(date +%s)"
echo "== watcher: why an ended claude is not started again; a restart in place"
# its On a few seconds back (an end in the same second as the On is not taken for one by a person)
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["last_on"] = int(time.time()) - 5' "$REPO" "$idw"
watch; e0=$(evn ended); kill -INT "$pw"; sleep 1.2; bump; watch
[ "$(jqe ".entries[\"$idw\"].want_on")" = false ] && last off | jq -r '.by + " " + .text' | seen -xF "watch its claude was ended in its pane (exit 0: /exit or Ctrl-C), not by asctl: no longer wanted on" \
	&& [ "$(evn ended)" = "$e0" ] && ! claude_now "wat2-$idw" >/dev/null 2>&1 \
	&& ok "exit 0 (the user ended it): taken for an Off, never started again" || bad "exit 0 (the user ended it): taken for an Off, never started again" "exit 0: $(last off) / $(ended) / want_on $(jqe ".entries[\"$idw\"].want_on")"
# wanted on again, as On leaves it, for the checks below (each writes its own exit record)
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(want_on=True, last_on=int(time.time()) - 5)' "$REPO" "$idw"
printf '1 %s %s\n' "$(date +%s)" "$(cat /proc/sys/kernel/random/boot_id)" > "$SD/exit/$idw"; bump; watch
ended | seen 'exit 1, .*not started again: it did not end by a signal' && ok "exit 1 (an error, not a signal): never started again" || bad "exit 1 (an error, not a signal): never started again" "exit 1: $(ended)"
printf '143 %s some-other-boot\n' "$(date +%s)" > "$SD/exit/$idw"; watch
ended | seen 'not started again: it ended before this boot' && ok "an exit of another boot: not started again" || bad "an exit of another boot: not started again" "other boot: $(ended)"
: > "$HOME/no-boot"; printf '143 %s\n' "$(( $(date +%s) + 1 ))" > "$SD/exit/$idw"; ASC_BOOT_ID="$HOME/no-boot" watch
ended | seen 'not started again: it ended before this boot' && ok "no boot id, here or in the record: not taken as this boot" || bad "no boot id, here or in the record: not taken as this boot" "empty boot: $(ended)"
rm -f "$SD/exit/$idw"; watch
ended | seen 'no exit record' && ok "no exit record: logged, not started" || bad "no exit record: logged, not started" "no record: $(ended)"
bootid=$(cat /proc/sys/kernel/random/boot_id); ppid_=$(tm display -p -t "=wat2-$idw:" '#{pane_pid}')
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
printf '143 %s %s %s\n' "$(( $(date +%s) - 3700 ))" "$bootid" "$ppid_" > "$SD/exit/$idw"; seed; watch
ended | seen 'it ended over 60 min ago' && ok "an end over an hour old: not started again" || bad "an end over an hour old: not started again" "age: $(ended)"
printf '143 %s %s %s\n' "$(date +%s)" "$bootid" 1 > "$SD/exit/$idw"; seed; bump; sleep 1.1; watch
ended | seen 'runs another process than the one asctl started' && ok "its pane is not the shell asctl-wrap left: not started" || bad "its pane is not the shell asctl-wrap left: not started" "pane pid: $(ended)"
printf '143 %s %s %s\n' "$(date +%s)" "$bootid" "$ppid_" > "$SD/exit/$idw"; seed; bump; tm copy-mode -t "=wat2-$idw:"; sleep 1.1; watch
ended | seen 'copy mode' && ok "its pane scrolled back: not started" || bad "its pane scrolled back: not started" "copy mode: $(ended)"
tm send-keys -t "=wat2-$idw:" -X cancel
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import cli, tmuxctl, registry
e = registry.find(registry.load(), sys.argv[2]); p = tmuxctl.panes(e["tmux"])[0]
tmuxctl.client_activity = lambda s: [int(time.time()) - 5]
assert "typed" in cli.pane_free(e, p["pane_id"], p["pane_pid"])
tmuxctl.client_activity = lambda s: None
assert "clients" in cli.pane_free(e, p["pane_id"], p["pane_pid"])
tmuxctl.client_activity = lambda s: [int(time.time()) - 500]
assert cli.pane_free(e, p["pane_id"], p["pane_pid"]) == ""' "$REPO" "$idw" && ok "someone typing in it (a recent key from a client): not started" || bad "someone typing in it (a recent key from a client): not started" "client activity check"
rm -f "$SD/exit/$idw"
# Odd values never crash a run nor pass for evidence.
python3 -I -c 'import sys, json; sys.path.insert(0, sys.argv[1]); from asc import registry
p = registry.state_dir() + "/watch.json"; d = json.load(open(p))
d["ended"][sys.argv[2]] = {"key": "x", "reason": "", "has": "yes"}; json.dump(d, open(p, "w"))
with registry.changing() as r: r["settings"] = ["on"]; r["entries"][sys.argv[2]]["rss_kb"] = "big"' "$REPO" "$idw"
f0=$(evn failed); watch; watch
[ "$(evn failed)" = "$f0" ] && ok "odd watch.json, settings and rss_kb: no crash, no failed events" || bad "odd watch.json, settings and rss_kb: no crash, no failed events" "odd values: $(last failed)"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import watch, events, registry
def boom(*a): raise RuntimeError("boom")
watch.cli.live_in = boom
st = watch._state(registry.state_dir()); n = len(registry.load()["entries"])
c = lambda: sum(1 for r in events.read(limit=10000) if r["kind"] == "failed" and r["text"] == "watch: RuntimeError: boom")
c0 = c(); watch._run(st); c1 = c(); watch._run(st); c2 = c()
assert c1 - c0 == n and c2 == c1, (n, c0, c1, c2)
watch.cli.live_in = lambda *a: None; watch._run(st)
assert not st["failed"], st["failed"]' "$REPO" && ok "an error with one entry: logged once while it lasts, the others go on" || bad "an error with one entry: logged once while it lasts, the others go on" "failed dedupe"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as r: r["settings"] = {"auto_restart": True}; r["entries"][sys.argv[2]]["rss_kb"] = 400000' "$REPO" "$idw"
# A restart keeps the session (the dead pane runs claude again), so whoever is attached stays.
printf '%s\n' "$T/moved" >> "$HOME/fake-trusted"
asctl off "$idw" --force >/dev/null; asctl on "$idw" >/dev/null
pw=$(claude_in "wat2-$idw") && ok "restart in place: claude up after on" || bad "restart in place: claude up after on" "no claude in wat2-$idw"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
born=$(tm display -p -t "=wat2-$idw:" '#{session_created} #{pane_id}')
seed; bump; watch; kill -TERM "$pw"; sleep 1.2; bump; watch
pn=$(claude_in "wat2-$idw") && [ "$(tm display -p -t "=wat2-$idw:" '#{session_created} #{pane_id}')" = "$born" ] \
	&& ok "restart in place: the same session and pane" || bad "restart in place: the same session and pane" "restart in place: $born vs $(tm display -p -t "=wat2-$idw:" '#{session_created} #{pane_id}') / $(ended) / $(last waiting) / $(last failed)"
pw=$pn
# Each check On makes still holds, and a refusal stamps nothing (it is tried again next run).
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
seed; bump; watch; kill -TERM "$pw"; sleep 1.2; bump; mv "$T/moved" "$T/moved.x"; watch
last waiting | jq -r .text | seen "folder $T/moved does not exist" && tm has-session -t "=wat2-$idw" && [ "$(jq ".entries[\"$idw\"].auto_restarted" "$REG")" = 1 ] \
	&& ok "On refuses (folder gone): its session kept, nothing stamped, said once" || bad "On refuses (folder gone): its session kept, nothing stamped, said once" "folder gone: $(last waiting) / $(jq ".entries[\"$idw\"].auto_restarted" "$REG")"
mv "$T/moved.x" "$T/moved"
tm split-window -t "=wat2-$idw:" -- sleep 300; seed; watch
last waiting | jq -r .text | seen 'has 2 panes' && ok "a session of 2 panes: not started again" || bad "a session of 2 panes: not started again" "2 panes: $(last waiting)"
tm kill-pane -t "$(tm list-panes -t "=wat2-$idw:" -F '#{pane_id} #{pane_current_command}' | awk '$2 == "sleep" {print $1}')"
asctl off "$idw" --force >/dev/null; asctl auto-restart off >/dev/null
}

case_watcher_others() {
# Setup: as watcher_reasons leaves its favorite: ended by a signal (an exit record), its end seen
# by the watcher but not started again (its folder gone, then a second pane; both undone), its
# folder trusted, its last restart long ago.
ended_setup eeeeeeee-0000-4000-8000-0000000000d2 eeeeeeee-0000-4000-8000-0000000000d3
ended_as_before 1
printf '%s\n' "$T/moved" >> "$HOME/fake-trusted"
bump; watch; kill -TERM "$pw"; sleep 1.2; bump; mv "$T/moved" "$T/moved.x"; watch
mv "$T/moved.x" "$T/moved"
tm split-window -t "=wat2-$idw:" -- sleep 300; seed; watch
last waiting | jq -r .text | seen 'has 2 panes' || stop "its end seen, not started again: a second pane"
tm kill-pane -t "$(tm list-panes -t "=wat2-$idw:" -F '#{pane_id} #{pane_current_command}' | awk '$2 == "sleep" {print $1}')"
echo "== watcher: said once, an action's lock, a claude started by hand, a second claude, broken files"
w1=$(evn waiting); mem 32000000 4800000; watch; mem 32000000 4700000; watch
[ "$(evn waiting)" = $((w1 + 1)) ] && ok "waiting: the same reason with other numbers is said once" || bad "waiting: the same reason with other numbers is said once" "waiting repeats: $w1 -> $(evn waiting)"
mem 32000000 16000000
# Its lock held by an action: the watcher leaves it to the next run.
flock "$SD/locks/$idw" sleep 3 & fl=$!; sleep 0.3; seed; watch
claude_now "wat2-$idw" >/dev/null 2>&1 && bad "an entry an action holds: left alone" "started while an action held it" || ok "an entry an action holds: left alone"
wait $fl; seed; watch; pw=$(claude_in "wat2-$idw") && ok "and started once the action is done" || bad "and started once the action is done" "not started after the lock: $(last waiting)"
[ "$(jq ".entries[\"$idw\"].auto_restarted_prev" "$REG")" = 1 ] && [ "$(jq ".entries[\"$idw\"].auto_restarted > 1" "$REG")" = true ] \
	&& ok "a restart keeps the one before it (1, set above)" || bad "a restart keeps the one before it (1, set above)" "stamps: $(jq -c ".entries[\"$idw\"] | [.auto_restarted, .auto_restarted_prev]" "$REG")"
# A claude started by hand in the pane after an end: that end is never acted on again.
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = 1' "$REPO" "$idw"
seed; bump; watch; kill -TERM "$pw"; sleep 1.2; bump
python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["auto_restarted"] = int(time.time())' "$REPO" "$idw"
watch; sleep 1.1; tm send-keys -t "=wat2-$idw:" "exec $ASC_CLAUDE --resume $WS2 --name wat2-$idw" Enter
ph=$(claude_in "wat2-$idw") && ok "a claude started by hand in its pane: up" || bad "a claude started by hand in its pane: up" "no claude in wat2-$idw"
watch
[ ! -e "$SD/exit/$idw" ] && ok "a claude started by hand after the end: the old exit record dropped" || bad "a claude started by hand after the end: the old exit record dropped" "stale exit record kept: $(cat "$SD/exit/$idw")"
# A second claude in its session: nothing there is sure to be about it (no rename typed).
touch "$HOME/fake-busy"; flagged; asctl rename "$idw" wat3 >/dev/null; rm -f "$HOME/fake-busy"
[ "$(jq -r ".entries[\"$idw\"].rename_pending" "$REG")" = "wat3-$idw" ] && ok "a rename while claude works: kept pending" || bad "a rename while claude works: kept pending" "rename not pending: $(jq -r .name "$HOME/.claude/sessions/$ph.json")"
cw=$(jq -r ".entries[\"$idw\"].cwd" "$REG")
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["cwd"] = sys.argv[3]' "$REPO" "$idw" "$HOME"
tm new-window -t "=wat3-$idw:" -c "$W" -- "$ASC_CLAUDE" --session-id eeeeeeee-0000-4000-8000-00000000000c
poll 5 live_has eeeeeeee-0000-4000-8000-00000000000c && ok "live: a second claude in its session" || bad "live: a second claude in its session" "not listed: $(asctl live)"
watch
[ "$(jq -r ".entries[\"$idw\"].cwd" "$REG")" = "$HOME" ] && ok "a second claude in the session: its folder not followed" || bad "a second claude in the session: its folder not followed" "followed with two claudes there: $(last followed)"
[ "$(jq -r .name "$HOME/.claude/sessions/$ph.json")" = "wat2-$idw" ] && ok "a second claude in the session: no rename typed" || bad "a second claude in the session: no rename typed" "renamed with two claudes there: $(last rename) / $(asctl live) / $(tm list-panes -s -t "=wat3-$idw:" -F '#{window_index} #{pane_id} #{pane_pid} #{pane_current_command} #{pane_dead}') / $(tm capture-pane -p -t "=wat3-$idw:1" | head -5)"
tm kill-window -t "=wat3-$idw:1"; sleep 0.5; watch
[ "$(jq -r .name "$HOME/.claude/sessions/$ph.json")" = "wat3-$idw" ] && ok "alone again: the pending rename sent" || bad "alone again: the pending rename sent" "pending rename after: $(jq -r .name "$HOME/.claude/sessions/$ph.json")"
[ "$(jq -r ".entries[\"$idw\"].cwd" "$REG")" = "$cw" ] && ok "and its folder followed again" || bad "and its folder followed again" "folder after: $(jq -r ".entries[\"$idw\"].cwd" "$REG") (want $cw)"
# Broken state files: the run goes on, from scratch.
echo '{"ended": [], "rename_tries": {"x": "y"}, "dups": 5}' > "$SD/watch.json"
python3 -c 'import json, sys, time; print(json.dumps([{"t": int(time.time()) - 30, "boot": "", "avail_pct": 50, "oom_kill": "3"}, {"t": "x"}, 7]))' > "$SD/memory.json"
watch && jq -e '.ended | type == "object"' "$SD/watch.json" >/dev/null && jq -e 'all(.[]; (.oom_kill | type) != "string")' "$SD/memory.json" >/dev/null \
	&& ok "broken watch.json and memory.json: the run goes on, odd samples dropped" || bad "broken watch.json and memory.json: the run goes on, odd samples dropped" "broken state: $(cat "$SD/watch.json")"
tm kill-session -t "=wat3-$idw"; idw_t=wat3
asctl off "$idw" --force >/dev/null; watch
claude_now "wat3-$idw" >/dev/null 2>&1 && bad "off: the watcher leaves it off" "off, and started anyway" || ok "off: the watcher leaves it off"
[ "$(jq -r ".entries[\"$idw\"].want_on" "$REG")" = false ] && ok "want_on only changed by off" || bad "want_on only changed by off" "want_on changed"
asctl auto-restart off >/dev/null
}

# shellcheck disable=SC2329  # helpers run only through poll
case_boot() {
# Setup, as the watcher tests left it: the tmux server up, not started by the unit (nothing has
# called systemctl yet); a favorite (idw) named wat3, off, its size known; and two other favorites
# for boot to leave alone ("boot: 1 started", "not started: resurrect on but off, on but
# resurrect off").
server_up
B1=bbbbbbbb-0000-4000-8000-000000000001 B2=bbbbbbbb-0000-4000-8000-000000000002 B3=bbbbbbbb-0000-4000-8000-000000000003
for x in "$B1" "$B2" "$B3"; do printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$x" > "$(tnew "$x" "$W")"; done
asctl fav "$B1" --name wat3 >/dev/null || stop "boot's favorite"
asctl fav "$B2" --name bootx >/dev/null || stop "a favorite boot leaves alone"
asctl fav "$B3" --name booty >/dev/null || stop "another favorite boot leaves alone"
idw=$(jq -r --arg s "$B1" '.entries[] | select(.session_id == $s) | .id4' "$REG")
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["rss_kb"] = 400000' "$REPO" "$idw" || stop "boot's favorite's size"
echo "== the tmux server unit, and boot"
SC="$HOME/systemctl.log"
asctl tmux-server | seen 'already runs' && [ ! -e "$SC" ] && ok "tmux-server with a server up: left as it is" || bad "tmux-server with a server up: left as it is" "tmux-server with a server up: $(asctl tmux-server 2>&1)"
# Before the reboot: idw on, resurrect on, rc off (a resurrect start still has rc); of the others,
# one with resurrect on that was off, the rest on with resurrect off.
asctl resurrect "$idw" on >/dev/null; asctl rc "$idw" off --next-start >/dev/null; asctl on "$idw" >/dev/null
claude_in "wat3-$idw" >/dev/null && ok "on before the reboot" || bad "on before the reboot" "no claude in wat3-$idw"
[ ! -e "$SC" ] && ok "on with a server up: asctl-tmux.service not started" || bad "on with a server up: asctl-tmux.service not started" "systemctl called: $(cat "$SC")"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d:
    others = sorted(i for i in d["entries"] if i != sys.argv[2])
    for n, i in enumerate(others):
        d["entries"][i].update(resurrect=n == 0, want_on=n != 0)' "$REPO" "$idw"
tmux_up() { tm display -p x >/dev/null 2>&1; }
tm kill-server; poll_gone 5 tmux_up || stop "the test tmux server ended"
touch "$HOME/fake-systemctl-fail"
errof on "$idw" | seen 'asctl-tmux.service did not start one: .*not found' && ! tm display -p x >/dev/null 2>&1 \
	&& ok "on, no server and no unit: refused, no server started by asctl itself" || bad "on, no server and no unit: refused, no server started by asctl itself" "on with no unit: $(errof on "$idw")"
rm -f "$HOME/fake-systemctl-fail"
# A port that takes connections (claude.ai, for boot) and one that refuses them.
python3 -c 'import socket, time
a, b = socket.socket(), socket.socket(); a.bind(("127.0.0.1", 0)); a.listen(8); b.bind(("127.0.0.1", 0))
print(a.getsockname()[1], b.getsockname()[1], flush=True); time.sleep(300)' > "$T/ports" & lp=$!
poll 5 [ -s "$T/ports" ] || stop "the test's two ports open"
read -r up_port _ < "$T/ports"
boot() { ASC_BY=boot asctl boot "$@"; }
# Its lock held by an action: boot waits (here 0 s), then leaves it.
: > "$SC"; flock "$SD/locks/$idw" sleep 3 & fl=$!; sleep 0.3; seed
nw0=$(jq -s '[.[] | select((.text // "") | test("did not answer"))] | length' "$SD/events.jsonl" 2>/dev/null || echo 0)
# the port answers: no network wait at all (2 s is this test's ceiling, not boot's 120 s default)
ASC_NET=127.0.0.1:$up_port boot --wait 0 --net-wait 2 >/dev/null 2>&1; rc=$?
[ "$(jq -s '[.[] | select((.text // "") | test("did not answer"))] | length' "$SD/events.jsonl")" = "$nw0" ] \
	&& ok "boot, claude.ai answering at once: no network wait logged" || bad "boot, claude.ai answering at once: no network wait logged" "net wait: $(last waiting)"
grep -qx -- '--user start asctl-tmux.service' "$SC" && [ "$(tm show -gv exit-empty)" = off ] \
	&& ok "boot, no server: asctl-tmux.service started (exit-empty off)" || bad "boot, no server: asctl-tmux.service started (exit-empty off)" "server at boot: $(cat "$SC")"
[ "$rc" = 1 ] && last waiting | seen 'not started yet: .*being started or stopped' && last refused | seen 'boot: not started in 0 s' \
	&& ok "boot: an entry an action holds waits, then is left (refused)" || bad "boot: an entry an action holds waits, then is left (refused)" "boot, lock held: rc $rc $(last waiting) $(last refused)"
wait $fl
mem 32000000 4000000; seed
ASC_NET=127.0.0.1:$up_port boot --wait 0 >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && last waiting | seen 'boot: not started yet: memory' && ! claude_now "wat3-$idw" >/dev/null 2>&1 \
	&& ok "boot, memory short: waits, then left" || bad "boot, memory short: waits, then left" "boot, memory: rc $rc $(last waiting)"
# Memory fine but no samples yet: boot takes one every 10 s (at 0, 10 and its deadline, 12 s).
mem 32000000 16000000; rm -f "$SD/memory.json"
ASC_NET=127.0.0.1:$up_port boot --wait 12 >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && last waiting | seen 'boot: not started yet: memory: watched for under 30 s' && ! claude_now "wat3-$idw" >/dev/null 2>&1 \
	&& ok "boot, memory fine but not watched 30 s: waits" || bad "boot, memory fine but not watched 30 s: waits" "boot, steady: rc $rc $(last waiting)"
jq -e 'length == 3 and .[1].t - .[0].t >= 9 and .[1].t - .[0].t <= 11' "$SD/memory.json" >/dev/null \
	&& ok "boot, waiting: a memory sample every 10 s" || bad "boot, waiting: a memory sample every 10 s" "boot samples: $(jq -c 'map(.t)' "$SD/memory.json")"
kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null; rm -f "$T/ports"
for x in $(jq -r '.entries[].id4' "$REG"); do asctl off "$x" --force >/dev/null 2>&1; asctl forget "$x" >/dev/null; done
}

# Boot after its real waits (split from case boot, which runs them: the 12 s "not watched 30 s"
# wait and its samples). Setup: as boot leaves it (no favorites); conversations of its own, a
# favorite (idw) named wat3, off but wanted on, resurrect on, rc off at its next start, its size
# known; one other with resurrect on that was off, one on with resurrect off; the two ports, as
# boot has them; steady memory seeded.
# shellcheck disable=SC2329  # helpers run only through poll
case_boot_after() {
server_up
B4=bbbbbbbb-0000-4000-8000-000000000004 B5=bbbbbbbb-0000-4000-8000-000000000005 B6=bbbbbbbb-0000-4000-8000-000000000006
for x in "$B4" "$B5" "$B6"; do printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$x" > "$(tnew "$x" "$W")"; done
asctl fav "$B4" --name wat3 >/dev/null || stop "boot's favorite, for boot after its waits"
asctl fav "$B5" --name bootx >/dev/null || stop "a favorite boot leaves alone, after its waits"
asctl fav "$B6" --name booty >/dev/null || stop "another favorite boot leaves alone, after its waits"
idw=$(jq -r --arg s "$B4" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl resurrect "$idw" on >/dev/null; asctl rc "$idw" off --next-start >/dev/null
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d:
    d["entries"][sys.argv[2]].update(rss_kb=400000, want_on=True)
    others = sorted(i for i in d["entries"] if i != sys.argv[2])
    for n, i in enumerate(others):
        d["entries"][i].update(resurrect=n == 0, want_on=n != 0)' "$REPO" "$idw" || stop "boot's favorites as before a reboot"
others=$(jq -r --arg w "$idw" '[.entries[] | select(.id4 != $w) | .tmux] | join(" ")' "$REG")
rm -f "$T/ports"  # boot's, its listener gone: never read as this one's
python3 -c 'import socket, time
a, b = socket.socket(), socket.socket(); a.bind(("127.0.0.1", 0)); a.listen(8); b.bind(("127.0.0.1", 0))
print(a.getsockname()[1], b.getsockname()[1], flush=True); time.sleep(300)' > "$T/ports" & lp=$!
poll 5 [ -s "$T/ports" ] || stop "the test's two ports open, for boot after its waits"
read -r up_port shut_port < "$T/ports"
boot() { ASC_BY=boot asctl boot "$@"; }
mem 32000000 16000000; seed
echo "== boot, after its waits"
# Two to bring back, on a clock of its own here (all else stubbed): a 30 s steady check before each,
# and in the 30 s pause after the first start a memory sample every 10 s.
bl=$(python3 -I -c 'import sys, types; sys.path.insert(0, sys.argv[1]); from asc import boot
c, seen = [100.0], []
def nap(s): c[0] += s
def add(s): seen.append(("sample", s["t"])); return []
def steady(samples, **k): seen.append(("steady", k.get("span"))); return ""
def start(e, started): seen.append(("start", e["tmux"], c[0])); started.append(e["tmux"])
es = {"a": {"id4": "a", "tmux": "a"}, "b": {"id4": "b", "tmux": "b"}}
boot.time = types.SimpleNamespace(time=lambda: c[0], sleep=nap)
boot.memory = types.SimpleNamespace(sample=lambda: {"t": c[0]}, add_sample=add, steady=steady, gate=lambda kb: "")
boot.registry = types.SimpleNamespace(load=lambda: {"entries": es})
boot.cli = types.SimpleNamespace(ensure_server=lambda: None, out=lambda s: seen.append(("out", s)))
boot._todo, boot._status, boot._network, boot._skip, boot._start = lambda: ["a", "b"], lambda *a, **k: None, lambda w: True, lambda e: None, start
assert boot._run(10 ** 9, 3600, 0) == 0
want = [("sample", 100), ("steady", 30), ("start", "a", 100), ("sample", 110), ("sample", 120),
        ("sample", 130), ("steady", 30), ("start", "b", 130), ("out", "boot: 2 started (a, b)")]
assert seen == want, seen' "$REPO" 2>&1) \
	&& ok "boot: a 30 s steady check before each start, a sample every 10 s in the 30 s pause between" \
	|| bad "boot: a 30 s steady check before each start, a sample every 10 s in the 30 s pause between" "boot loop: $(tail -n 1 <<<"$bl")"
# Resurrect turned off while boot waits: left, with nothing said.
seed; flock "$SD/locks/$idw" sleep 1.5 & fl=$!; sleep 0.3
(ASC_NET=127.0.0.1:$up_port boot --wait 4 > "$T/boot.out" 2>&1; echo $? >> "$T/boot.out") & bp=$!; sleep 0.7
jq -e --arg i "$idw" '.done == false and .todo == [$i] and (.why | test("being started or stopped"))' "$SD/boot.json" >/dev/null \
	&& ! flock -n "$SD/boot.lock" true && [ "$(stat -c %a "$SD/boot.json")" = 600 ] \
	&& ok "boot.json while boot runs (its lock held): what it still brings back, and why it waits (0600)" || bad "boot.json while boot runs (its lock held): what it still brings back, and why it waits (0600)" "boot.json mid-boot: $(cat "$SD/boot.json")"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["resurrect"] = False' "$REPO" "$idw"
wait $fl $bp
jq -e '.done == true and .todo == []' "$SD/boot.json" >/dev/null && ok "boot.json once boot ends: done" || bad "boot.json once boot ends: done" "boot.json after: $(cat "$SD/boot.json")"
python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from asc import boot, registry
boot._status([sys.argv[2], "9999"], "x")
assert json.load(open(registry.state_dir() + "/boot.json"))["todo"] == [], "kept"' "$REPO" "$idw" \
	&& ok "boot.json leaves out a favorite turned off, resurrect off or forgotten since" || bad "boot.json leaves out a favorite turned off, resurrect off or forgotten since" "boot.json kept one no longer wanted"
seen -x 'boot: 0 started' "$T/boot.out" && seen -x 0 "$T/boot.out" && ! claude_now "wat3-$idw" >/dev/null 2>&1 \
	&& ok "resurrect off while boot waits: left" || bad "resurrect off while boot waits: left" "resurrect off mid-boot: $(cat "$T/boot.out")"
asctl resurrect "$idw" on >/dev/null; asctl rc "$idw" off --next-start >/dev/null
# Stopped while it waits (memory short): a SIGTERM ends it as an exit, so boot.json says done.
mem 32000000 4000000; seed; rm -f "$SD/boot.json"
ASC_BY=boot ASC_NET=127.0.0.1:$up_port "$REPO/bin/asctl" boot --wait 60 >/dev/null 2>&1 & bp=$!
boot_waits() { jq -e '.done == false and (.why | startswith("memory"))' "$SD/boot.json" >/dev/null 2>&1; }
poll 5 boot_waits && ok "boot, memory short: boot.json says it waits for memory" || bad "boot, memory short: boot.json says it waits for memory" "boot.json: $(cat "$SD/boot.json" 2>&1)"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" = 143 ] && jq -e '.done == true' "$SD/boot.json" >/dev/null && ok "boot stopped (SIGTERM): exit 143, boot.json done" || bad "boot stopped (SIGTERM): exit 143, boot.json done" "boot stopped: rc $rc $(cat "$SD/boot.json")"
mem 32000000 16000000
mem 32000000 16000000; seed; nw=$(jq -s '[.[] | select((.text // "") | test("did not answer"))] | length' "$SD/events.jsonl")
flock "$SD/boot.lock" sleep 2 & fl=$!; sleep 0.3
errof boot | seen 'another asctl boot is running' && ok "one boot at a time" || bad "one boot at a time" "two boots: $(errof boot)"
wait $fl
t0=$(date +%s); out=$(ASC_NET=127.0.0.1:$up_port boot --net-wait 30 --wait 60 2>&1); rc=$?
[ "$rc" = 0 ] && seen -x "boot: 1 started (wat3-$idw)" <<<"$out" && claude_in "wat3-$idw" >/dev/null \
	&& ok "boot: the favorite with resurrect on that was on is started" || bad "boot: the favorite with resurrect on that was on is started" "boot: rc $rc $out"
lastargs | seen -- "--resume .*--remote-control wat3-$idw" && ok "with rc (resurrect), rc being off" || bad "with rc (resurrect), rc being off" "boot args: $(lastargs)"
last on | seen '"by":"boot"' && ok "logged as boot's" || bad "logged as boot's" "on event: $(last on)"
[ "$(jq -s '[.[] | select((.text // "") | test("did not answer"))] | length' "$SD/events.jsonl")" = "$nw" ] && [ $(( $(date +%s) - t0 )) -lt 25 ] \
	&& ok "claude.ai answering: no wait" || bad "claude.ai answering: no wait" "net wait with the port up: $(( $(date +%s) - t0 )) s"
n=0; for o in $others; do tm has-session -t "=$o" 2>/dev/null && n=$((n + 1)); done
[ "$n" = 0 ] && ok "not started: resurrect on but off, on but resurrect off" || bad "not started: resurrect on but off, on but resurrect off" "boot started others: $(tm ls)"
non=$(evn on) nref=$(evn refused); out=$(ASC_NET=127.0.0.1:$up_port boot --net-wait 0 2>&1)
seen "wat3-$idw: its tmux session is up already" <<<"$out" && [ "$(evn on)" = "$non" ] && [ "$(evn refused)" = "$nref" ] \
	&& ok "boot again: a session up already is left as it is" || bad "boot again: a session up already is left as it is" "boot, up already: $out"
tm kill-session -t "=wat3-$idw"; sleep 0.5
out=$(ASC_NET=127.0.0.1:$shut_port boot --net-wait 1 --wait 60 2>&1)
last waiting | seen "127.0.0.1:$shut_port did not answer in 1 s; starting anyway" && [ "$(evn on)" = $((non + 1)) ] \
	&& ok "claude.ai not answering: started anyway after the wait" || bad "claude.ai not answering: started anyway after the wait" "net down: $out $(last waiting)"
kill "$lp" 2>/dev/null
}

# The watcher and a claude a start left at Claude Code's trust prompt (run last: a watcher run
# adds memory samples and events the cases before count).
case_trust_watch() {
server_up
mkdir -p "$HOME/twait"
asctl new "$HOME/twait" --name twait >/dev/null; idt=$(jq -r --arg c "$HOME/twait" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG")
[ -n "$idt" ] && [ "$(jqe ".entries[\"$idt\"].awaiting_trust.mode")" = auto ] || stop "a new favorite whose claude waits at the trust prompt"
endsof() { jq -s --arg i "$idt" '[.[] | select(.kind == "ended" and .id4 == $i)] | length' "$SD/events.jsonl"; }
ne=$(endsof); watch
[ "$(endsof)" = "$ne" ] && [ "$(jqe ".entries[\"$idt\"].awaiting_trust.mode")" = auto ] \
	&& ok "watch: a claude at the trust prompt is not an end, its mark kept" || bad "watch: a claude at the trust prompt is not an end, its mark kept" "watch: $(last ended) / $(jqe ".entries[\"$idt\"].awaiting_trust")"
# the prompt answered by hand in its pane: the watcher drops the mark
# shellcheck disable=SC2329  # run only through poll
ysel() { tm capture-pane -p -t "=twait-$idt:" | seen "❯ Yes, I trust this folder"; }
tm send-keys -t "=twait-$idt:" Down; poll 3 ysel || stop "Yes selected at the prompt by hand"
tm send-keys -t "=twait-$idt:" Enter
claude_in "twait-$idt" >/dev/null || stop "its claude up after the prompt was answered by hand"
watch
[ "$(jqe ".entries[\"$idt\"].awaiting_trust")" = null ] && last trusted | seen "answered in its pane (not by asctl)" \
	&& ok "watch: a trust prompt answered in its pane: the mark dropped, logged" || bad "watch: a trust prompt answered in its pane: the mark dropped, logged" "watch: $(jqe ".entries[\"$idt\"].awaiting_trust") / $(last trusted)"
asctl off "$idt" --force >/dev/null; asctl forget "$idt" >/dev/null
}

case_asctl_setup() {
# Setup: a tmux server up (the section turns continuum on in it).
server_up
echo "== asctl setup (a fake user manager: tests/asc/bin/systemctl)"
# A home of its own: its fake units must not change how On starts the tmux server above.
H2="$T/h2" F2="$T/h2/fake-units"; mkdir -p "$H2" "$T/linger"
# A template's instance, its name put together at run time (the privacy check reads x@y.z as an
# email); the units setup disables, as setup.json lists them.
AT=@; IM="tmux${AT}main.service"
ALL="[\"envtmux.service\",\"shtmux.service\",\"tmux.service\",\"$IM\"]"
su2() { HOME="$H2" ASC_LINGER_DIR="$T/linger" "$REPO/bin/asctl" setup "$@" 2>&1; }
SUD="$H2/.config/systemd/user" SJ="$H2/.local/state/agent-session-control/setup.json" R2="$H2/.local/state/agent-session-control/registry.json"
en() { [ -e "$F2/enabled/$1" ]; }
calls() { grep -c -E "^--user ($1)" "$H2/systemctl.log" 2>/dev/null || true; }
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "asctl's units are not installed (asctl-tmux.service, asctl-boot.service" <<<"$out" && [ "$(calls 'enable|disable|start|daemon-reload')" = 0 ] \
	&& ok "setup, units not installed: refused, nothing changed" || bad "setup, units not installed: refused, nothing changed" "setup, no units: rc $rc $out"
mkdir -p "$F2/enabled"
for u in asctl-tmux.service asctl-boot.service asctl-watch.timer asctl-dash.socket; do echo "ExecStart=/x/bin/asctl run" > "$F2/$u"; done
echo "ExecStart=/usr/bin/tmux new-session -d" > "$F2/tmux.service"; : > "$F2/enabled/tmux.service"
echo "ExecStart=/usr/bin/python3 -m http.server" > "$F2/web.service"; : > "$F2/enabled/web.service"
echo "ExecStart=/usr/bin/tmux -L other start-server" > "$F2/asctl-old.service"; : > "$F2/enabled/asctl-old.service"
echo "ExecStart=/usr/bin/env TERM=xterm tmux new-session -d -s envtmux" > "$F2/envtmux.service"; : > "$F2/enabled/envtmux.service"
echo "ExecStart=/usr/bin/env python3 tmux" > "$F2/notmux.service"; : > "$F2/enabled/notmux.service"
echo "ExecStart=/bin/sh -c tmux new-session -d" > "$F2/shtmux.service"; : > "$F2/enabled/shtmux.service"
# a template enabled as one instance: systemd lists the template, the link names the instance
echo "ExecStart=/usr/bin/tmux -L %i start-server" > "$F2/tmux@.service"; cp "$F2/tmux@.service" "$F2/$IM"
: > "$F2/enabled/tmux@.service"; : > "$F2/enabled/$IM"
mkdir -p "$SUD/default.target.wants"; ln -s "$SUD/tmux@.service" "$SUD/default.target.wants/$IM"
mkdir -p "$H2/.local/state/tmux-claude-restore"; : > "$H2/.local/state/tmux-claude-restore/manifest.json"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "an earlier tmux-claude-restore install is here (its manifest $H2/.local/state/tmux-claude-restore/manifest.json)" <<<"$out" && en tmux.service \
	&& ok "setup, an old tmux-claude-restore install: refused (its manifest)" || bad "setup, an old tmux-claude-restore install: refused (its manifest)" "setup, old manifest: rc $rc $out"
rm -r "$H2/.local/state/tmux-claude-restore"
printf '%s\n' "set -g mouse on" "# >>> tmux-claude-restore >>> (managed by /old/tcr/install.sh; edits here are overwritten)" "# <<< tmux-claude-restore <<<" > "$H2/.tmux.conf"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "its block in $H2/.tmux.conf (installed by /old/tcr/install.sh)" <<<"$out" \
	&& ok "setup, its block in the tmux config: refused, its installer named" || bad "setup, its block in the tmux config: refused, its installer named" "setup, old block: rc $rc $out"
printf '%s\n' "set -g mouse on" "# set -g @continuum-restore 'on'" "set -g @continuum-restore 'off'" "set -g @continuum-boot \"on\"  # at boot" > "$H2/.tmux.conf"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "$H2/.tmux.conf:4: @continuum-boot 'on'" <<<"$out" && ! seen ":2: @continuum" <<<"$out" && ! seen ":3: @continuum" <<<"$out" \
	&& ok "setup, continuum's boot on in the config: refused, the line named (a comment and 'off' are not)" || bad "setup, continuum's boot on in the config: refused, the line named (a comment and 'off' are not)" "setup, continuum config: rc $rc $out"
printf '%s\n' "source-file -q ~/.tmux.conf.local" > "$H2/.tmux.conf"; printf '%s\n' "set -g @continuum-restore 'on'" > "$H2/.tmux.conf.local"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "$H2/.tmux.conf.local:1: @continuum-restore 'on'" <<<"$out" \
	&& ok "setup, continuum's restore on in a file the config sources (source-file -q ~/…): refused" || bad "setup, continuum's restore on in a file the config sources (source-file -q ~/…): refused" "setup, sourced continuum: rc $rc $out"
rm "$H2/.tmux.conf.local"
mkdir -p "$H2/.config/tmux"; printf '%s\n' "set-option -gq @continuum-restore on" > "$H2/.config/tmux/tmux.conf"; : > "$H2/.tmux.conf"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "$H2/.config/tmux/tmux.conf:1: @continuum-restore 'on'" <<<"$out" \
	&& ok "setup, continuum's restore on in the XDG config (set-option -gq): refused" || bad "setup, continuum's restore on in the XDG config (set-option -gq): refused" "setup, XDG continuum: rc $rc $out"
rm -r "$H2/.config/tmux"; tm set -g @continuum-restore on
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "still on in the running tmux server (@continuum-restore on): your tmux config no longer turns it on" <<<"$out" \
	&& seen "  tmux -L $ASC_TMUX_SOCKET set -g @continuum-restore off" <<<"$out" && ! seen "@continuum-boot" <<<"$out" \
	&& ok "setup, continuum's restore on only in the running server: refused, the tmux command that turns it off named" \
	|| bad "setup, continuum's restore on only in the running server: refused, the tmux command that turns it off named" "setup, server continuum: rc $rc $out"
printf '%s\n' "set -g @continuum-boot on" > "$H2/.tmux.conf"
out=$(su2 --yes); rc=$?
: > "$H2/.tmux.conf"; tm set -gu @continuum-restore
[ "$rc" = 1 ] && seen "$H2/.tmux.conf:1: @continuum-boot 'on'; the running tmux server: @continuum-restore on): set" <<<"$out" \
	&& ! seen "still on in the running" <<<"$out" \
	&& ok "setup, continuum on in the config and the server: the config first" || bad "setup, continuum on in the config and the server: the config first" "setup, config and server continuum: rc $rc $out"
touch "$F2/fail-show-environment"; out=$(su2 --yes); rc=$?; rm "$F2/fail-show-environment"
[ "$rc" = 1 ] && seen "cannot reach your systemd user manager (systemctl --user: Failed to connect to bus" <<<"$out" && en tmux.service \
	&& ok "setup, the user manager not answering: refused as that (not as units missing)" || bad "setup, the user manager not answering: refused as that (not as units missing)" "setup, no manager: rc $rc $out"
out=$(su2 </dev/null); rc=$?
[ "$rc" = 1 ] && seen "disable tmux.service, which runs tmux" <<<"$out" && seen "enable asctl-tmux.service, asctl-boot.service, asctl-watch.timer, asctl-dash.socket" <<<"$out" \
	&& seen "run asctl setup --yes to do it" <<<"$out" && en tmux.service && ! en asctl-tmux.service && ! [ -e "$SUD/tmux-spawn-.scope.d/asctl.conf" ] \
	&& seen -x "  - turn auto-restart on (a first setup; asctl auto-restart off turns it off)" <<<"$out" && ! jq -e '.settings' "$R2" >/dev/null 2>&1 \
	&& ok "setup, no terminal and no --yes: shows the plan (a first setup: auto-restart on too), changes nothing" || bad "setup, no terminal and no --yes: shows the plan (a first setup: auto-restart on too), changes nothing" "setup, no --yes: rc $rc $out"
U=$(id -un)
seen -xF "  - turn linger on (loginctl enable-linger $U): your units then start at boot, before you log in" <<<"$out" && ! [ -e "$H2/loginctl.log" ] && ! [ -e "$T/linger/$U" ] \
	&& ok "setup's plan: linger on (it is off); loginctl not run before a yes, nor by a refusal" || bad "setup's plan: linger on (it is off); loginctl not run before a yes, nor by a refusal" "plan: $out / $(cat "$H2/loginctl.log" 2>&1)"
out=$(su2 --yes); rc=$?
dropin_ok() { cmp -s "$SUD/tmux-spawn-.scope.d/asctl.conf" "$REPO/systemd/tmux-spawn-.scope.d/asctl.conf" && [ "$(stat -c %a "$SUD/tmux-spawn-.scope.d/asctl.conf")" = 644 ]; }
[ "$rc" = 0 ] && ! en tmux.service && ! en envtmux.service && ! en shtmux.service && ! en $IM && en web.service && en asctl-old.service && en notmux.service && dropin_ok \
	&& en asctl-tmux.service && en asctl-boot.service && en asctl-watch.timer && en asctl-dash.socket \
	&& [ -e "$F2/active/asctl-watch.timer" ] && [ -e "$F2/active/asctl-dash.socket" ] && ! [ -e "$F2/active/asctl-tmux.service" ] \
	&& ok "setup --yes: the drop-in, the units that run tmux disabled (through env, sh -c, a template's instance; others left), asctl's units on, timer and socket started" || bad "setup --yes: the drop-in, the units that run tmux disabled (through env, sh -c, a template's instance; others left), asctl's units on, timer and socket started" "setup --yes: rc $rc $out"
[ "$(jq -c .disabled "$SJ")" = "$ALL" ] && [ "$(stat -c %a "$SJ")" = 600 ] \
	&& ok "what it disabled is recorded (setup.json, 0600)" || bad "what it disabled is recorded (setup.json, 0600)" "  setup.json: $(cat "$SJ" 2>&1)"
[ "$(cat "$H2/loginctl.log")" = "--no-ask-password enable-linger -- $U" ] && [ -e "$T/linger/$U" ] && seen -x "turned linger on" <<<"$out" \
	&& seen -x "asctl is set up: favorites with resurrect on come back at the next boot" <<<"$out" \
	&& jq -s -e '[.[] | select(.kind == "setting")] | last.text == "linger on (asctl setup)"' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "setup --yes turns linger on, last: loginctl --no-ask-password enable-linger -- <user>, the file there, said and logged" || bad "setup --yes turns linger on, last: loginctl --no-ask-password enable-linger -- <user>, the file there, said and logged" "linger: $out / $(cat "$H2/loginctl.log" 2>&1) / $(tail -2 "$H2/.local/state/agent-session-control/events.jsonl")"
seen "note: the dashboard has no config yet: $H2/.config/agent-session-control/dash.json" <<<"$out" && ! seen "note: linger" <<<"$out" \
	&& ok "notes: no dashboard config (none about linger: setup turns it on)" || bad "notes: no dashboard config (none about linger: setup turns it on)" "  notes: $out"
jq -s -e 'last | .kind == "setup" and .by == "cli" and (.text | test("disabled tmux.service"))' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "logged (kind setup)" || bad "logged (kind setup)" "  setup event: $(tail -1 "$H2/.local/state/agent-session-control/events.jsonl")"
[ "$(jq -c .settings "$R2")" = '{"auto_restart":true}' ] && seen -x "turned auto-restart on" <<<"$out" \
	&& jq -s -e '[.[] | select(.kind == "setting" and (.text | startswith("auto-restart")))] | length == 1 and last.text == "auto-restart on (a first setup)"' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "a first setup turns auto-restart on, said and logged (a setting)" || bad "a first setup turns auto-restart on, said and logged (a setting)" "settings: $(jq -c .settings "$R2" 2>&1) / $out"
n=$(calls 'enable|disable|start')
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && seen "asctl is set up already: nothing to do" <<<"$out" && [ "$(calls 'enable|disable|start')" = "$n" ] && ! seen "linger" <<<"$out" && ! seen "auto-restart" <<<"$out" \
	&& ok "setup again: nothing to do, nothing called (and no linger note with linger on)" || bad "setup again: nothing to do, nothing called (and no linger note with linger on)" "setup again: rc $rc $out"
echo "# mine" >> "$SUD/tmux-spawn-.scope.d/asctl.conf"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && seen "asctl.conf is not the one asctl ships: left as it is" <<<"$out" && tail -1 "$SUD/tmux-spawn-.scope.d/asctl.conf" | seen -x "# mine" \
	&& ok "setup, a changed drop-in: left as it is, said so" || bad "setup, a changed drop-in: left as it is, said so" "setup, changed drop-in: rc $rc $out"
out=$(su2 --remove --yes); rc=$?
[ "$rc" = 0 ] && ! en asctl-tmux.service && ! en asctl-boot.service && ! en asctl-watch.timer && ! en asctl-dash.socket && ! [ -e "$F2/active/asctl-watch.timer" ] \
	&& en tmux.service && en envtmux.service && en $IM && [ -e "$SUD/tmux-spawn-.scope.d/asctl.conf" ] && ! [ -e "$SJ" ] && seen "is not the one asctl ships: left as it is" <<<"$out" \
	&& ok "setup --remove: asctl's units off, tmux.service enabled again, a changed drop-in left" || bad "setup --remove: asctl's units off, tmux.service enabled again, a changed drop-in left" "setup --remove: rc $rc $out"
seen -xF "  note: linger stays on (other things of yours may use it): loginctl disable-linger $U turns it off" <<<"$out" && [ -e "$T/linger/$U" ] && [ "$(wc -l < "$H2/loginctl.log")" = 1 ] \
	&& ok "setup --remove: linger left on, said so" || bad "setup --remove: linger left on, said so" "remove, linger: $out / $(cat "$H2/loginctl.log" 2>&1)"
! seen "^--user stop.*asctl-tmux.service" "$H2/systemctl.log" && ok "the tmux server unit never stopped" || bad "the tmux server unit never stopped" "  asctl-tmux.service was stopped"
out=$(su2 --remove --yes); rc=$?
[ "$rc" = 0 ] && seen "asctl is not set up: nothing to do" <<<"$out" && ok "setup --remove again: nothing to do" || bad "setup --remove again: nothing to do" "remove again: rc $rc $out"
rm "$SUD/tmux-spawn-.scope.d/asctl.conf" "$T/linger/$U"; : > "$F2/fail-enable-asctl-tmux.service"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "setup stopped part way (wrote .*; disabled $IM): systemctl --user enable" <<<"$out" && ! en tmux.service && [ "$(jq -c .disabled "$SJ")" = "$ALL" ] \
	&& jq -s -e 'last | .kind == "failed"' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "setup failing part way: says what it did, logged failed, the disabled unit recorded" || bad "setup failing part way: says what it did, logged failed, the disabled unit recorded" "setup part way: rc $rc $out"
[ "$(wc -l < "$H2/loginctl.log")" = 1 ] && ! [ -e "$T/linger/$U" ] && ! seen "linger" <<<"${out#*setup stopped part way}" \
	&& ok "linger is last: not tried when a step before it fails" || bad "linger is last: not tried when a step before it fails" "part way, linger: $out / $(cat "$H2/loginctl.log")"
rm "$F2/fail-enable-asctl-tmux.service"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && en asctl-tmux.service && ! seen "disable tmux.service" <<<"$out" && [ -e "$T/linger/$U" ] && ok "setup again finishes it" || bad "setup again finishes it" "  setup again: rc $rc $out"
out=$(su2 --remove --yes); rc=$?
[ "$rc" = 0 ] && en tmux.service && ! [ -e "$SUD/tmux-spawn-.scope.d/asctl.conf" ] && ! [ -e "$SJ" ] \
	&& ok "then --remove: tmux.service enabled again, the unchanged drop-in removed" || bad "then --remove: tmux.service enabled again, the unchanged drop-in removed" "  remove after: rc $rc $out"
: > "$F2/fail-disable-tmux.service"
out=$(su2 --yes); rc=$?; rm "$F2/fail-disable-tmux.service"
[ "$rc" = 1 ] && seen "disabled envtmux.service; disabled shtmux.service): systemctl --user disable tmux.service" <<<"$out" && ! en envtmux.service && en tmux.service \
	&& [ "$(jq -c .disabled "$SJ")" = "$ALL" ] \
	&& ok "setup, a disable failing part way: the ones before it recorded as disabled" || bad "setup, a disable failing part way: the ones before it recorded as disabled" "setup, disable part way: rc $rc $out"
out=$(su2 --remove --yes); rc=$?
[ "$rc" = 0 ] && en envtmux.service && en shtmux.service && en tmux.service && ! [ -e "$SJ" ] \
	&& ok "--remove after it: those enabled again" || bad "--remove after it: those enabled again" "  remove after part way: rc $rc $out"
: > "$F2/global-tmux.service"
out=$(su2 --yes); rc=$?
[ "$rc" = 1 ] && seen "tmux.service is still enabled (enabled for every user?" <<<"$out" && ! en asctl-tmux.service \
	&& [ "$(jq '.disabled | index("tmux.service")' "$SJ")" = null ] && jq -e '.disabled | index("envtmux.service")' "$SJ" >/dev/null \
	&& ok "setup, a tmux unit a disable does not turn off: stops, says why, and does not record it" || bad "setup, a tmux unit a disable does not turn off: stops, says why, and does not record it" "setup, global unit: rc $rc $out $(cat "$SJ")"
rm "$F2/global-tmux.service"
# auto-restart at setup again: one turned off stays off; an earlier user's (units enabled, never set) stays unset;
# a registry that cannot be read is left alone
su2 --remove --yes >/dev/null; jq '.settings = {"start_limit": 70}' "$R2" > "$T/r2" && cp "$T/r2" "$R2"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && [ "$(jq -cS .settings "$R2")" = '{"auto_restart":true,"start_limit":70}' ] && seen -x "turned auto-restart on" <<<"$out" \
	&& ok "a first setup with settings that hold no auto-restart (a start limit): turned on, the limit kept" || bad "a first setup with settings that hold no auto-restart (a start limit): turned on, the limit kept" "limit only: rc $rc $(jq -c .settings "$R2") $out"
su2 --remove --yes >/dev/null; HOME="$H2" "$REPO/bin/asctl" auto-restart off >/dev/null
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && en asctl-tmux.service && [ "$(jq -cS .settings "$R2")" = '{"auto_restart":false,"start_limit":70}' ] && ! seen "auto-restart" <<<"$out" \
	&& ok "setup with auto-restart turned off before: it stays off" || bad "setup with auto-restart turned off before: it stays off" "off kept: rc $rc $(jq -c .settings "$R2") $out"
jq 'del(.settings)' "$R2" > "$T/r2" && cp "$T/r2" "$R2"; rm "$F2/enabled/asctl-dash.socket"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && en asctl-dash.socket && ! jq -e 'has("settings")' "$R2" >/dev/null && ! seen "auto-restart" <<<"$out" \
	&& ok "setup of one already set up (a unit enabled again), auto-restart never set: left unset (off)" || bad "setup of one already set up (a unit enabled again), auto-restart never set: left unset (off)" "earlier user: rc $rc $(jq -c . "$R2") $out"
su2 --remove --yes >/dev/null; echo '{not json' > "$R2"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$R2")" = '{not json' ] && ! seen "auto-restart" <<<"$out" \
	&& ok "setup with a registry that cannot be read: auto-restart left alone (the registry untouched)" || bad "setup with a registry that cannot be read: auto-restart left alone (the registry untouched)" "unreadable: rc $rc $(cat "$R2") $out"
su2 --remove --yes >/dev/null; rm "$R2"
# Listing the enabled services: a real failure (a message) refuses; none enabled (systemd 255 says
# that with exit 1 and no output) is no failure (issue #1)
: > "$F2/fail-list-unit-files"; out=$(su2 --yes); rc=$?; rm "$F2/fail-list-unit-files"
[ "$rc" = 1 ] && seen "systemctl --user list-unit-files: Failed to list unit files: Access denied" <<<"$out" && ! en asctl-tmux.service && en tmux.service \
	&& ok "setup, listing the enabled services failing: refused, its message said, nothing changed" || bad "setup, listing the enabled services failing: refused, its message said, nothing changed" "list fails: rc $rc $out"
mkdir -p "$T/en-kept"; mv "$F2"/enabled/*.service "$T/en-kept/"
out=$(su2 --yes); rc=$?
[ "$rc" = 0 ] && en asctl-tmux.service && en asctl-dash.socket && ! seen "disable" <<<"$out" && ! [ -e "$SJ" ] \
	&& ok "setup with no user service enabled (listed as none, exit 1): set up, nothing to disable" || bad "setup with no user service enabled (listed as none, exit 1): set up, nothing to disable" "none enabled: rc $rc $out"
su2 --remove --yes >/dev/null; mv "$T/en-kept"/* "$F2/enabled/"; rm -f "$R2"
# Linger refused (polkit), no loginctl, a yes with no file, no answer: the rest stays done, said, logged, exit 1
rm -f "$T/linger/$U"; : > "$H2/fake-loginctl-refuse"
out=$(su2 --yes); rc=$?; rm "$H2/fake-loginctl-refuse"
[ "$rc" = 1 ] && en asctl-tmux.service && [ -e "$F2/active/asctl-dash.socket" ] && ! [ -e "$T/linger/$U" ] \
	&& seen -xF "linger is still off (Could not enable linger: Interactive authentication required.): your units start only once you log in, so a reboot brings nothing back until then. An admin turns it on with: sudo loginctl enable-linger $U" <<<"$out" \
	&& seen -x "asctl is set up, but favorites with resurrect on come back only once you log in after a boot" <<<"$out" && ! seen "asctl is set up: " <<<"$out" \
	&& jq -s -e '.[-2].kind == "setup" and (.[-2].text | test("enabled asctl-tmux")) and .[-1].kind == "failed" and .[-1].text == "setup: linger not turned on: Could not enable linger: Interactive authentication required."' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "setup, linger refused (polkit): the rest done, the admin's command said, logged failed, exit 1" || bad "setup, linger refused (polkit): the rest done, the admin's command said, logged failed, exit 1" "refused: rc $rc $out / $(tail -2 "$H2/.local/state/agent-session-control/events.jsonl")"
ns=$(jq -s '[.[] | select(.kind == "setup")] | length' "$H2/.local/state/agent-session-control/events.jsonl")
out=$(ASC_LOGINCTL="$T/no-loginctl" su2 --yes); rc=$?
[ "$rc" = 1 ] && seen -F "linger is still off (loginctl: [Errno 2] No such file or directory: '$T/no-loginctl'): " <<<"$out" && seen -xF "  - turn linger on (loginctl enable-linger $U): your units then start at boot, before you log in" <<<"$out" \
	&& [ "$(jq -s '[.[] | select(.kind == "setup")] | length' "$H2/.local/state/agent-session-control/events.jsonl")" = "$ns" ] && jq -s -e 'last | .kind == "failed"' "$H2/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "setup, no loginctl: said why, exit 1; only linger was missing, so no setup event" || bad "setup, no loginctl: said why, exit 1; only linger was missing, so no setup event" "no loginctl: rc $rc $out / $(tail -2 "$H2/.local/state/agent-session-control/events.jsonl")"
: > "$H2/fake-loginctl-yes-only"; out=$(su2 --yes); rc=$?; rm "$H2/fake-loginctl-yes-only"
[ "$rc" = 1 ] && seen -F "linger is still off (loginctl said yes, but linger is still off): " <<<"$out" && ! seen -x "turned linger on" <<<"$out" \
	&& ok "setup, loginctl says yes but no linger file: not taken as on" || bad "setup, loginctl says yes but no linger file: not taken as on" "yes only: rc $rc $out"
hang() { HOME="$H2" python3 -I -c 'import sys, time; sys.path.insert(0, sys.argv[1]); from asc import setup
setup.LOGINCTL_S = 1; t = time.monotonic(); w = setup._enable_linger(); print(w, "|", round(time.monotonic() - t))' "$REPO"; }
: > "$H2/fake-loginctl-hang"; h=$(hang); rm "$H2/fake-loginctl-hang"
[ "$h" = "loginctl: no answer in 1 s | 1" ] && ! [ -e "$T/linger/$U" ] \
	&& ok "loginctl not answering: given up after its time, said so" || bad "loginctl not answering: given up after its time, said so" "hang: $h"
out=$(su2 --remove --yes); rc=$?
[ "$rc" = 0 ] && ! seen "linger" <<<"$out" && ok "setup --remove with linger off: nothing said of it" || bad "setup --remove with linger off: nothing said of it" "remove, linger off: rc $rc $out"
rm -f "$R2"
ud() { HOME="$H2" XDG_CONFIG_HOME="$1" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import setup; print(setup.unit_dir())' "$REPO"; }
[ "$(ud "$T/shellcfg")" = "$H2/.config/systemd/user" ] && echo "XDG_CONFIG_HOME=$H2/mgrcfg" > "$F2/environment" && [ "$(ud "$T/shellcfg")" = "$H2/mgrcfg/systemd/user" ] \
	&& ok "the unit folder follows the manager's XDG_CONFIG_HOME, not the shell's" || bad "the unit folder follows the manager's XDG_CONFIG_HOME, not the shell's" "unit_dir: $(ud "$T/shellcfg")"
rm "$F2/environment"
}

# A tmux that does not answer (as on 2026-11-07, when every tmux run from a systemd unit got
# "server exited unexpectedly"): a socket that hangs up on each client says just that. It is never
# taken for "no server": nothing starts one, nothing acts, and what is not known is said.
# shellcheck disable=SC2329  # helpers run only through poll
# The helpers of the MCP prompt cases (mcp_prompt, mcp_trust).
mcp_helpers() {
mid() { jq -r --arg c "$1" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG"; }
mkeys() { grep -c ' mcp: ' "$HOME/claude-args.log"; }
mcpdir() {  # $1: a folder in $HOME, made, its .mcp.json declaring the servers $2...
	local d="$HOME/$1" n s=""; shift; mkdir -p "$d"
	for n in "$@"; do s="$s${s:+,}\"$n\":{\"command\":\"x\"}"; done
	printf '{"mcpServers":{%s}}\n' "$s" > "$d/.mcp.json"; }
fresh() {  # asctl new of the folder $HOME/$1, trusted: $out, $id, $k0 (the MCP keys before)
	printf '%s\n' "$HOME/$1" >> "$HOME/fake-trusted"; k0=$(mkeys); out=$(asctl new "$HOME/$1" --name "$1"); id=$(mid "$HOME/$1"); }
escd() {  # $1: the folder's name; $2: what the event says: Esc pressed, nothing else, its claude up, logged
	[ -n "$id" ] && claude_now "$1-$id" >/dev/null && [ "$(mkeys)" = $((k0 + 1)) ] && grep ' mcp: ' "$HOME/claude-args.log" | tail -1 | seen ' mcp: esc$' \
		&& last mcp | seen -F "$2" && asctl list | seen -E "^$id  $1-$id +on "; }
left() {  # $1: the folder's name; $2: what Claude Code asks: left at it, nothing pressed, marked, logged, listed
	seen -F "waiting: $1-$id: its claude waits: Claude Code asks: '$2'" <<<"$out" \
		&& [ "$(mkeys)" = "$k0" ] && ! claude_now "$1-$id" >/dev/null && [ "$(jqe ".entries[\"$id\"].awaiting_trust.prompt")" = "$2" ] \
		&& last prompt | seen -F "Claude Code asks: '$2'" && asctl list | seen -E "^$id  $1-$id +waiting at a prompt "; }
gone() { asctl off "$id" --force >/dev/null; asctl forget "$id" >/dev/null; }
one="New MCP server found in this project: supa"
}

case_mcp_prompt() {
server_up
echo "== Claude Code's prompts for new MCP servers: Esc (none used) at a new favorite's start only; any other prompt left, named"
mcp_helpers
mcpdir mcpa supa; mcpdir mcpmany supa beta
# first, what is read as Claude Code's MCP prompts, and .mcp.json, from screens and files (before any start a change here could stop)
mp() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli
s = sys.stdin.read(); print(cli.mcp_prompt(s, sys.argv[2]), "|", cli.prompt_title(s))' "$REPO" "$1"; }
scr() { printf '%s\n' "────────" "$one" "MCP servers may execute code." "${1:-  Use this MCP server}" \
	"  Use this and all future MCP servers in this project" "${2:-❯ Continue without using this MCP server}" "" "${4:-Enter to confirm · Esc to cancel}" "${3:-}"; }
[ "$(scr | mp "$HOME/mcpa")" = "('supa',) | $one" ] && [ "$(scr "❯ Use this MCP server" "  Continue without using this MCP server" | mp "$HOME/mcpa")" = "('supa',) | $one" ] \
	&& [ "$(scr "" "" " > quoted above the box" | mp "$HOME/mcpa")" = "None | " ] && [ "$(scr | mp "$HOME/mcpb/nothing")" = "None | $one" ] \
	&& [ "$(scr "  Use it" | mp "$HOME/mcpa")" = "None | $one" ] && [ "$(scr "" "" "" "Enter to confirm · Esc to go back" | mp "$HOME/mcpa")" = "None | $one" ] \
	&& ok "mcp_prompt, one server: only the prompt as the last lines, its three choices and footer, the server one of .mcp.json's" || bad "mcp_prompt, one server: only the prompt as the last lines, its three choices and footer, the server one of .mcp.json's" "$(scr | mp "$HOME/mcpa") / $(scr "  Use it" | mp "$HOME/mcpa") / $(scr "" "" "" "Enter to confirm · Esc to go back" | mp "$HOME/mcpa")"
many() { printf '%s\n' "────────" "${1:-2} new MCP servers found in this project" "Select any you wish to enable." "MCP servers may execute code." "❯ [✔] supa" \
	"${2:-  [ ] beta}" "     Enable selected" "${3:- Space to select · Esc to reject all}"; }
two="2 new MCP servers found in this project"
[ "$(many | mp "$HOME/mcpmany")" = "('supa', 'beta') | $two" ] && [ "$(many 3 | mp "$HOME/mcpmany")" = "None | 3 new MCP servers found in this project" ] \
	&& [ "$(many "" "  [✔] supa" | mp "$HOME/mcpmany")" = "None | $two" ] && [ "$(many "" "↓ [✔] beta" | mp "$HOME/mcpmany")" = "None | $two" ] \
	&& [ "$(many "" "" " Space to select · Enter to confirm · Esc to reject all" | mp "$HOME/mcpmany")" = "None | $two" ] \
	&& [ "$(many "" "  [✔] other" | mp "$HOME/mcpmany")" = "None | $two" ] && [ "$(many | grep -v '^Select any' | mp "$HOME/mcpmany")" = "None | $two" ] \
	&& [ "$(printf '%s\n' "────────" "Something else" "Enter to confirm · Esc to cancel" | mp "$HOME/mcpmany")" = "None | Something else" ] \
	&& ok "mcp_prompt, several: the count the rows listed (not scrolled), no name twice, its fixed lines and footer, each of .mcp.json's; another dialog not it" || bad "mcp_prompt, several: the count the rows listed (not scrolled), no name twice, its fixed lines and footer, each of .mcp.json's; another dialog not it" "$(many | mp "$HOME/mcpmany") / $(many 3 | mp "$HOME/mcpmany") / $(many "" "  [✔] supa" | mp "$HOME/mcpmany") / $(many "" "↓ [✔] beta" | mp "$HOME/mcpmany")"
mkdir -p "$HOME/mcpf" "$HOME/mcpg" "$HOME/mcph"; mkfifo "$HOME/mcpf/.mcp.json"
printf '{"mcpServers":{"supa":{}}}' > "$HOME/mcpg/.mcp.json"; head -c $((1 << 20)) /dev/zero | tr '\0' ' ' >> "$HOME/mcpg/.mcp.json"
printf '[%.0s' $(seq 1 5000) > "$HOME/mcph/.mcp.json"
ms() { timeout 5 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli; print(sorted(cli.mcp_servers(sys.argv[2])))' "$REPO" "$1"; }
[ "$(ms "$HOME/mcpa")" = "['supa']" ] && [ "$(ms "$HOME/mcpf")" = "[]" ] && [ "$(ms "$HOME/mcpg")" = "[]" ] && [ "$(ms "$HOME/mcph")" = "[]" ] \
	&& ok "mcp_servers: .mcp.json read; a FIFO never waited on, one over 1 MB or too deep not read" || bad "mcp_servers: .mcp.json read; a FIFO never waited on, one over 1 MB or too deep not read" "$(ms "$HOME/mcpa") / $(ms "$HOME/mcpf") / $(ms "$HOME/mcpg") / $(ms "$HOME/mcph")"
echo supa > "$HOME/fake-mcp"
mcpdir mcpa supa; fresh mcpa; ida=$id
escd mcpa "MCP server supa of $HOME/mcpa/.mcp.json: not used (Esc" \
	&& ok "new: Claude Code's prompt for a new MCP server of .mcp.json: Esc, its claude up, logged" || bad "new: Claude Code's prompt for a new MCP server of .mcp.json: Esc, its claude up, logged" "new: $out / $(last mcp) / $(grep ' mcp: ' "$HOME/claude-args.log" | tail -2)"
# the prompt again at a start that is not a new favorite's (as for a server added since): never answered
again() { asctl off "$ida" --force >/dev/null; grep -vxF "$HOME/mcpa" "$HOME/fake-mcp-done" > "$T/md"; cp "$T/md" "$HOME/fake-mcp-done"; k0=$(mkeys); out=$(asctl on "$ida"); }
again
seen -xF "waiting: mcpa-$ida: its claude waits: Claude Code asks: '$one'; answer it in its pane (tmux attach -t =mcpa-$ida); Off closes it" <<<"$out" && left mcpa "$one" \
	&& ok "on (not a new favorite): Claude Code's MCP prompt left, named, nothing pressed" || bad "on (not a new favorite): Claude Code's MCP prompt left, named, nothing pressed" "$out / $(mkeys) / $(last prompt) / $(asctl list)"
endsof() { jq -s --arg i "$ida" '[.[] | select(.kind == "ended" and .id4 == $i)] | length' "$SD/events.jsonl"; }
ne=$(endsof); watch
[ "$(endsof)" = "$ne" ] && [ "$(jqe ".entries[\"$ida\"].awaiting_trust.prompt")" = "$one" ] \
	&& ok "watch: a claude at another prompt of Claude Code's is not an end, its mark kept" || bad "watch: a claude at another prompt of Claude Code's is not an end, its mark kept" "watch: $(last ended) / $(jqe ".entries[\"$ida\"].awaiting_trust")"
tm send-keys -t "=mcpa-$ida:" Enter  # answered by hand in its pane: Continue without
claude_in "mcpa-$ida" >/dev/null || stop "its claude up after the MCP prompt was answered by hand"
watch
[ "$(jqe ".entries[\"$ida\"].awaiting_trust")" = null ] && last on | seen -F "came up past Claude Code's prompt '$one', answered in its pane (not by asctl)" \
	&& ok "watch: another prompt answered in its pane: the mark dropped, logged" || bad "watch: another prompt answered in its pane: the mark dropped, logged" "watch: $(jqe ".entries[\"$ida\"].awaiting_trust") / $(last on)"
again
asctl off "$ida" >/dev/null && ! tm has-session -t "=mcpa-$ida" 2>/dev/null && [ "$(jqe ".entries[\"$ida\"].awaiting_trust")" = null ] \
	&& last off | seen "its claude closed at Claude Code's prompt, not answered" \
	&& ok "off of a claude at another prompt: closed without --force, the mark gone" || bad "off of a claude at another prompt: closed without --force, the mark gone" "off: $(last off) / $(jqe ".entries[\"$ida\"].awaiting_trust")"
echo "== a new favorite's MCP prompts: Esc only when every line of it is as Claude Code draws it"
echo 0 > "$HOME/fake-mcp-sel"; mcpdir mcpsel supa; fresh mcpsel; rm -f "$HOME/fake-mcp-sel"
escd mcpsel "MCP server supa of $HOME/mcpsel/.mcp.json: not used" \
	&& ok "new: an MCP prompt with another choice selected: Esc all the same (not used, wherever the selection is)" || bad "new: an MCP prompt with another choice selected: Esc all the same (not used, wherever the selection is)" "$out / $(grep ' mcp: ' "$HOME/claude-args.log" | tail -1)"
gone
printf '%s\n' supa beta > "$HOME/fake-mcp-many"; mcpdir mcpmany supa beta; fresh mcpmany; rm -f "$HOME/fake-mcp-many"
escd mcpmany "MCP servers supa, beta of $HOME/mcpmany/.mcp.json: none used (Esc" \
	&& ok "new: Claude Code's prompt for several new MCP servers (all ticked): Esc, none used, its claude up" || bad "new: Claude Code's prompt for several new MCP servers (all ticked): Esc, none used, its claude up" "$out / $(last mcp) / $(grep ' mcp: ' "$HOME/claude-args.log" | tail -1)"
gone
echo other > "$HOME/fake-mcp"; mcpdir mcpother supa; fresh mcpother; echo supa > "$HOME/fake-mcp"
left mcpother "New MCP server found in this project: other" && ok "new: an MCP prompt for a server .mcp.json does not declare: left, named, nothing pressed" || bad "new: an MCP prompt for a server .mcp.json does not declare: left, named, nothing pressed" "$out / $(mkeys) / $(last prompt) / $(asctl list)"
gone
mkdir -p "$HOME/mcpnone"; fresh mcpnone
left mcpnone "$one" && ok "new: an MCP prompt in a folder with no .mcp.json: left, nothing pressed" || bad "new: an MCP prompt in a folder with no .mcp.json: left, nothing pressed" "$out / $(mkeys)"
gone
printf '%s\n' supa other > "$HOME/fake-mcp-many"; mcpdir mcpmix supa; fresh mcpmix; rm -f "$HOME/fake-mcp-many"
left mcpmix "2 new MCP servers found in this project" && ok "new: a prompt for several MCP servers, one not of .mcp.json: left, named, nothing pressed" || bad "new: a prompt for several MCP servers, one not of .mcp.json: left, named, nothing pressed" "$out / $(mkeys) / $(asctl list)"
gone
printf 's%s\n' 1 2 3 4 5 6 7 > "$HOME/fake-mcp-many"; mcpdir mcplong s1 s2 s3 s4 s5 s6 s7; fresh mcplong; rm -f "$HOME/fake-mcp-many"
left mcplong "7 new MCP servers found in this project" && ok "new: a prompt for more MCP servers than it shows (its list scrolls): left, nothing pressed" || bad "new: a prompt for more MCP servers than it shows (its list scrolls): left, nothing pressed" "$out / $(mkeys)"
gone
touch "$HOME/fake-mcp-stuck"; mcpdir mcpstuck supa; fresh mcpstuck; rm -f "$HOME/fake-mcp-stuck"
seen -F "(still shown 5 s after Esc: the answer was not taken)" <<<"$out" && left mcpstuck "$one" \
	&& ok "new: an Esc the MCP prompt does not take: left at it after 5 s, said" || bad "new: an Esc the MCP prompt does not take: left at it after 5 s, said" "$out / $(asctl list)"
gone
touch "$HOME/fake-mcp-late"; mcpdir mcpcopy supa; printf '%s\n' "$HOME/mcpcopy" >> "$HOME/fake-trusted"; k0=$(mkeys)
asctl new "$HOME/mcpcopy" --name mcpcopy > "$T/copy.out" 2>&1 & np=$!
cs() { tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^mcpcopy-'; }
poll 5 cs >/dev/null || stop "the session of a new favorite whose MCP prompt shows late"
tm copy-mode -t "=$(cs):"  # as a person scrolling back: a key would go to copy mode, not to the prompt
wait "$np"; rm -f "$HOME/fake-mcp-late"; out=$(cat "$T/copy.out"); id=$(mid "$HOME/mcpcopy")
seen -F "(not answered: its session is not that one pane, the pane is in copy mode, or the prompt changed)" <<<"$out" && left mcpcopy "$one" \
	&& ok "new: an MCP prompt in a pane in copy mode: left, nothing pressed, said" || bad "new: an MCP prompt in a pane in copy mode: left, nothing pressed, said" "$out / $(mkeys) / $(asctl list)"
gone
rm -f "$HOME/fake-mcp" "$HOME/fake-mcp-done"
asctl off "$ida" --force >/dev/null; asctl forget "$ida" >/dev/null
}

# Claude Code's trust prompt, then its MCP prompt (split off case mcp_prompt: these ran after its
# 20 s of other MCP prompts). Setup: the MCP helpers, Claude Code answering "supa" for .mcp.json.
case_mcp_trust() {
server_up
mcp_helpers
echo supa > "$HOME/fake-mcp"
echo "== a folder not trusted yet, with an MCP server: trust, then the MCP prompt"
mcpdir mcpb supa; out=$(asctl new "$HOME/mcpb" --name mcpb); idb=$(mid "$HOME/mcpb")
asctl list | seen -E "^$idb  mcpb-$idb +waiting for trust " || stop "a new favorite waiting for trust" "$out / $(asctl list)"
nb=$(jqe ".entries[\"$idb\"].awaiting_trust.new")  # marked as a new favorite's start
k0=$(mkeys); [ "$nb" = true ] && asctl trust "$idb" >/dev/null && claude_now "mcpb-$idb" >/dev/null && [ "$(mkeys)" = $((k0 + 1)) ] \
	&& last mcp | seen "MCP server supa of $HOME/mcpb/.mcp.json: not used" && [ "$(jqe ".entries[\"$idb\"].awaiting_trust")" = null ] \
	&& ok "trust after a new favorite's start, then Claude Code's MCP prompt: Esc, its claude up, the mark gone" || bad "trust after a new favorite's start, then Claude Code's MCP prompt: Esc, its claude up, the mark gone" "marked new: $nb / trust: $(last mcp) / $(last failed) / $(asctl list)"
# the same folder untrusted again, started by On (not a new favorite's start): trust, then its MCP prompt left
asctl off "$idb" --force >/dev/null; grep -vxF "$HOME/mcpb" "$HOME/fake-trusted" > "$T/ft"; cp "$T/ft" "$HOME/fake-trusted"
grep -vxF "$HOME/mcpb" "$HOME/fake-mcp-done" > "$T/md"; cp "$T/md" "$HOME/fake-mcp-done"
out=$(asctl on "$idb"); asctl list | seen -E "^$idb  mcpb-$idb +waiting for trust " || stop "On of a favorite whose folder is not trusted: waiting for trust" "$out / $(asctl list)"
nb=$(jqe ".entries[\"$idb\"].awaiting_trust.new")  # not marked as a new favorite's start
k0=$(mkeys); out=$(asctl trust "$idb"); id=$idb
[ "$nb" = false ] && left mcpb "$one" && ok "trust after On (not a new favorite's start), then the MCP prompt: left, named, nothing pressed" || bad "trust after On (not a new favorite's start), then the MCP prompt: left, named, nothing pressed" "marked new: $nb / trust: $out / $(asctl list)"
printf '%s\n' supa other > "$HOME/fake-mcp-many"
mcpdir mcpc supa; out=$(asctl new "$HOME/mcpc" --name mcpc); idc=$(mid "$HOME/mcpc")
asctl list | seen -E "^$idc  mcpc-$idc +waiting for trust " || stop "another new favorite waiting for trust" "$out / $(asctl list)"
k0=$(mkeys); out=$(asctl trust "$idc"); rc=$?; rm -f "$HOME/fake-mcp-many"
[ $rc = 0 ] && seen -F "waiting: mcpc-$idc: its claude waits: Claude Code asks: '2 new MCP servers found in this project'" <<<"$out" \
	&& seen -xF "$HOME/mcpc" "$HOME/fake-trusted" && [ "$(mkeys)" = "$k0" ] && asctl list | seen -E "^$idc  mcpc-$idc +waiting at a prompt " \
	&& [ "$(jqe ".entries[\"$idc\"].awaiting_trust.prompt")" = "2 new MCP servers found in this project" ] \
	&& ok "trust, then another prompt: trusted, left at it, named (not \"waiting for trust\")" || bad "trust, then another prompt: trusted, left at it, named (not \"waiting for trust\")" "trust $rc: $out / $(asctl list)"
out=$(errof trust "$idc")
seen "does not show in 'mcpc-$idc'" <<<"$out" && ok "trust refused at another prompt: nothing answered" || bad "trust refused at another prompt: nothing answered" "trust again: $out"
rm -f "$HOME/fake-mcp" "$HOME/fake-mcp-done"
for x in "$idb" "$idc"; do asctl off "$x" --force >/dev/null; asctl forget "$x" >/dev/null; done
}

# Claude Code's trust prompt and dialog footers as each version draws them. The fake draws
# 2.1.353's by default (the cases before); here screens read by the matchers alone, then starts
# on the fake drawing 2.1.351's and 2.1.340's ($HOME/fake-cc).
case_trust_layouts() {
server_up
mcp_helpers
echo "== the trust prompt as 2.1.353 draws it, read line by line; 2.1.351's and 2.1.340's at a start"
tp() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import cli
s = sys.stdin.read(); print(cli.trust_prompt(s, sys.argv[2]), cli.yes_selected(s), "|", cli.prompt_title(s))' "$REPO" "$1"; }
F=/srv/a-rather-long-folder-name/that-wraps/in-a-narrow-pane
new353() {  # $1: "yes" for Yes selected; $2: the folder's lines (default: $F on two │ lines); $3: a line under the footer
	local fl=${2:-}; [ -n "$fl" ] || fl=" │ ${F:0:30}"$'\n'" │ ${F:30}"
	printf '%s\n' "────────" " Trust this folder?" "" "$fl" "" " Files here can run code without asking. Learn more" ""
	if [ "$1" = yes ]; then printf '%s\n' "   No, exit" " ❯ Yes, I trust this folder"; else printf '%s\n' " ❯ No, exit" "   Yes, I trust this folder"; fi
	printf '%s\n' "" " enter to confirm · esc to cancel" ${3:+"$3"}; }
t="Trust this folder?"
[ "$(new353 no | tp "$F")" = "True False | $t" ] && [ "$(new353 yes | tp "$F")" = "True True | $t" ] \
	&& [ "$(new353 no | tp "${F:0:30}")" = "False False | $t" ] && [ "$(new353 no " $F" | tp "$F")" = "True False | $t" ] \
	&& [ "$(new353 no | grep -v 'Files here' | tp "$F")" = "False False | $t" ] \
	&& [ "$(new353 no " │ ${F:0:30}"$'\n'" ${F:30}" | tp "$F")" = "False False | $t" ] \
	&& [ "$(new353 no " ${F:0:30}"$'\n'" ${F:30}" | tp "$F")" = "False False | $t" ] \
	&& [ "$(new353 no " ${F:0:30}"$'\n'" ${F:30}" | tp "${F:0:30}")" = "False False | $t" ] \
	&& [ "$(new353 no "" " > quoted, with more under it" | tp "$F")" = "False False | " ] \
	&& [ "$(new353 no | sed 's/enter to confirm/Enter to confirm/' | tp "$F")" = "True False | $t" ] \
	&& ok "trust_prompt, 2.1.353's: its folder the lines under the title (│ lines joined, or one that fits; two plain lines none); only as the last lines; either case" || bad "trust_prompt, 2.1.353's: its folder the lines under the title (│ lines joined, or one that fits; two plain lines none); only as the last lines; either case" "$(new353 no | tp "$F") / $(new353 yes | tp "$F") / $(new353 no " $F" | tp "$F") / $(new353 no | grep -v 'Files here' | tp "$F") / $(new353 no " │ ${F:0:30}"$'\n'" ${F:30}" | tp "$F") / $(new353 no " ${F:0:30}"$'\n'" ${F:30}" | tp "$F") / $(new353 no " ${F:0:30}"$'\n'" ${F:30}" | tp "${F:0:30}") / $(new353 no "" " > quoted, with more under it" | tp "$F")"
dlg() { printf '%s\n' "────────" " Pick one" " ❯ a" " $1" | tp "$F"; }
[ "$(printf '%s\n' "────────" " > a question" "" "✻ Thinking… (esc to interrupt)" | tp "$F")" = "False False | " ] \
	&& [ "$(dlg "↑/↓ to move · Esc to go back")" = "False False | Pick one" ] && [ "$(dlg "enter to confirm")" = "False False | Pick one" ] \
	&& [ "$(dlg "Press Enter to continue · Esc to cancel (2 of 3)")" = "False False | Pick one" ] && [ "$(dlg "✻ Thinking… (3s · esc to interrupt)")" = "False False | " ] \
	&& [ "$(dlg "✶ Cooking… · esc to interrupt")" = "False False | " ] && [ "$(dlg "↑/↓ to move · ctrl+esc to quit")" = "False False | " ] \
	&& ok "a dialog's footer: a hint of its own (Enter to confirm, Esc to ...), not a spinner's esc to interrupt" || bad "a dialog's footer: a hint of its own (Enter to confirm, Esc to ...), not a spinner's esc to interrupt" "$(dlg "↑/↓ to move · Esc to go back") / $(dlg "enter to confirm") / $(dlg "Press Enter to continue · Esc to cancel (2 of 3)") / $(dlg "✻ Thinking… (3s · esc to interrupt)") / $(dlg "✶ Cooking… · esc to interrupt") / $(dlg "↑/↓ to move · ctrl+esc to quit")"
old351() {  # $1: lines of the explanation (a narrow pane wraps it onto more)
	printf '%s\n' "────────" " Accessing workspace:" " $F" " Quick safety check: Is this a project you created or one you trust?"
	for _ in $(seq 1 "$1"); do echo " (Like your own code, a well-known open source project, or work from your team.)"; done
	printf '%s\n' " Files here can run code and change settings without asking. Security guide" " ❯ No, exit" "   Yes, I trust this folder" " enter to confirm · esc to cancel"; }
[ "$(old351 2 | tp "$F")" = "True False | Accessing workspace:" ] && [ "$(old351 15 | tp "$F" | cut -d'|' -f1)" = "True False " ] \
	&& [ "$(old351 16 | tp "$F" | cut -d'|' -f1)" = "False False " ] \
	&& ok "trust_prompt, 2.1.351's: its footer in lower case; its title up to 20 lines from the bottom (a narrow pane), not further" || bad "trust_prompt, 2.1.351's: its footer in lower case; its title up to 20 lines from the bottom (a narrow pane), not further" "$(old351 2 | tp "$F") / $(old351 15 | tp "$F") / $(old351 16 | tp "$F")"
oldstart() {  # $1: the Claude Code the fake draws as: new on a folder not trusted waits, trust brings its claude up
	echo "$1" > "$HOME/fake-cc"; mkdir -p "$HOME/old$1"
	out=$(asctl new "$HOME/old$1" --name "old$1"); id=$(mid "$HOME/old$1")
	asctl list | seen -E "^$id  old$1-$id +waiting for trust " && asctl trust "$id" >/dev/null && claude_now "old$1-$id" >/dev/null \
		&& seen -xF "$HOME/old$1" "$HOME/fake-trusted"; }
oldstart 351 && ok "new on a folder not trusted, the prompt as 351 draws it: waiting for trust, then trust: its claude up" || bad "new on a folder not trusted, the prompt as 351 draws it: waiting for trust, then trust: its claude up" "$out / $(asctl list)"
gone
oldstart 340 && ok "new on a folder not trusted, the prompt as 340 draws it: waiting for trust, then trust: its claude up" || bad "new on a folder not trusted, the prompt as 340 draws it: waiting for trust, then trust: its claude up" "$out / $(asctl list)"
gone
echo supa > "$HOME/fake-mcp"; mcpdir mcp340 supa; fresh mcp340
escd mcp340 "MCP server supa of $HOME/mcp340/.mcp.json: not used (Esc" \
	&& ok "new: the MCP prompt as 2.1.340 draws it (Esc to reject, capitalised): Esc, its claude up" || bad "new: the MCP prompt as 2.1.340 draws it (Esc to reject, capitalised): Esc, its claude up" "$out / $(last mcp)"
gone
printf '%s\n' supa beta > "$HOME/fake-mcp-many"; mcpdir mcp340m supa beta; fresh mcp340m; rm -f "$HOME/fake-mcp-many"
escd mcp340m "MCP servers supa, beta of $HOME/mcp340m/.mcp.json: none used (Esc" \
	&& ok "new: the prompt for several MCP servers as 2.1.340 draws it (capitalised): Esc, its claude up" || bad "new: the prompt for several MCP servers as 2.1.340 draws it (capitalised): Esc, its claude up" "$out / $(last mcp)"
gone
rm -f "$HOME/fake-cc" "$HOME/fake-mcp" "$HOME/fake-mcp-done"
}

case_off_survivor() {
server_up
echo "== off of a claude that SIGTERM does not end"
mkdir -p "$HOME/deaf"; printf '%s\n' "$HOME/deaf" >> "$HOME/fake-trusted"
touch "$HOME/fake-deaf-term"  # SIGTERM ignored: the hangup of its closed session ends it
asctl new "$HOME/deaf" --name deaf >/dev/null; idd=$(jq -r --arg c "$HOME/deaf" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG")
pd=$(claude_now "deaf-$idd") || stop "a claude that ignores SIGTERM"
out=$(asctl off "$idd" 2>&1); rc=$?; rm -f "$HOME/fake-deaf-term"
[ $rc = 0 ] && seen "claude $pd still runs 10 s after SIGTERM; closing its tmux session anyway" <<<"$out" && seen "^off: deaf-$idd\$" <<<"$out" \
	&& ! kill -0 "$pd" 2>/dev/null && ! tm has-session -t "=deaf-$idd" 2>/dev/null && last off | seen "claude $pd ended once its tmux session closed (not on SIGTERM)" \
	&& ok "off: a claude past its SIGTERM that the closed session ends: off, said how it ended" || bad "off: a claude past its SIGTERM that the closed session ends: off, said how it ended" "off $rc: $out / $(last off)"
# shellcheck disable=SC2329  # run only through poll
pdgone() { ! kill -0 "$pd" 2>/dev/null; }
poll 5 pdgone || stop "the claude that the closed session ended, gone"  # (off waits for it: no wait here)
touch "$HOME/fake-deaf"  # SIGTERM and SIGHUP ignored: it lives on
asctl on "$idd" >/dev/null; pd=$(claude_now "deaf-$idd") || stop "a claude that ignores SIGTERM and SIGHUP"
offs=$(jq -s --arg i "$idd" '[.[] | select(.kind == "off" and .id4 == $i)] | length' "$SD/events.jsonl")
out=$(asctl off "$idd" 2>&1 >/dev/null); rc=$?
seen "asctl: claude $pd still runs after SIGTERM and with its tmux session 'deaf-$idd' closed: it runs on outside tmux (it is marked off; end it by hand)" <<<"$out" \
	&& kill -0 "$pd" 2>/dev/null && ! tm has-session -t "=deaf-$idd" 2>/dev/null && [ "$(jqe ".entries[\"$idd\"].want_on")" = false ] \
	&& last failed | seen "off: claude $pd still runs after SIGTERM" && [ "$(jq -s --arg i "$idd" '[.[] | select(.kind == "off" and .id4 == $i)] | length' "$SD/events.jsonl")" = "$offs" ] \
	&& asctl list | seen -E "^$idd  deaf-$idd +on \(outside its tmux session\)" && [ "$rc" = 1 ] \
	&& ok "off: a claude that neither SIGTERM nor the closed session ends: a failure, said, never logged as off" || bad "off: a claude that neither SIGTERM nor the closed session ends: a failure, said, never logged as off" "off: $out / rc $rc / $(last failed) / $(asctl list)"
kill -9 "$pd"; rm -f "$HOME/fake-deaf"
poll 5 pdgone || stop "the claude that ignored SIGTERM, ended by hand"
asctl forget "$idd" >/dev/null
}

case_shell_start() {
# Setup: the tmux server up; a folder of its own, trusted; a ~/.bashrc of this case's (removed at
# the end) that sets what a terminal would get, moves away (cd /), and shadows cd, exec and shift.
server_up
echo "== claude starts through the user's bash, read as a terminal's (~/.bashrc)"
mkdir -p "$HOME/rcw"; printf '%s\n' "$HOME/rcw" >> "$HOME/fake-trusted"
cat > "$HOME/.bashrc" <<'RC'
export ASC_RC_SEEN=yes PATH="$HOME/rcbin:$PATH"
cd /
alias cd='echo no'; cd() { echo no; }; exec() { echo no; }; shift() { echo no; }
RC
envof() { tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null | seen -x -- "$2"; }
asctl new "$HOME/rcw" --name rcw >/dev/null; idr=$(jq -r --arg c "$HOME/rcw" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG")
pr=$(claude_now "rcw-$idr")
[ -n "$pr" ] && envof "$pr" ASC_RC_SEEN=yes && envof "$pr" "PATH=$HOME/rcbin:$PATH" && [ "$(readlink "/proc/$pr/cwd")" = "$HOME/rcw" ] \
	&& [ "$(ps -o ppid= -p "$pr" | tr -d ' ')" = "$(tm display -p -t "=rcw-$idr:" '#{pane_pid}')" ] \
	&& ok "claude started through bash -i: what ~/.bashrc sets, in its own folder (the rc's cd, cd, exec and shift shadowed), asctl-wrap's child" \
	|| bad "claude started through bash -i: what ~/.bashrc sets, in its own folder (the rc's cd, cd, exec and shift shadowed), asctl-wrap's child" "rc start: pid ${pr:-none} ppid $(ps -o ppid= -p "$pr" 2>&1 | tr -d ' ') pane $(tm display -p -t "=rcw-$idr:" '#{pane_pid}' 2>&1) cwd $(readlink "/proc/$pr/cwd" 2>&1) env $(tr '\0' ' ' < "/proc/$pr/environ" 2>&1 | grep -o 'ASC_RC_SEEN=[a-z]*')"
# Ended (here by a signal), it leaves the pane's shell in charge of the terminal: what is typed
# there runs. (Had bash forked claude, its job control would have given claude a process group
# and the terminal of its own, and the shell after it could not read.)
[ -n "$pr" ] && [ "$(ps -o pgid= -p "$pr" | tr -d ' ')" = "$(tm display -p -t "=rcw-$idr:" '#{pane_pid}')" ] && kill -TERM "$pr"
# shellcheck disable=SC2329  # run only through poll
typed() { [ "$(cat "$T/rc-typed" 2>/dev/null)" = typed ]; }
tm send-keys -t "=rcw-$idr:" "echo typed > '$T/rc-typed'" Enter; poll 5 typed \
	&& ok "through bash: claude in the pane's process group; once it ends, the pane's shell runs what is typed" \
	|| bad "through bash: claude in the pane's process group; once it ends, the pane's shell runs what is typed" "after claude: $(tm capture-pane -p -t "=rcw-$idr:" 2>&1 | grep -v '^$' | tail -3)"
asctl off "$idr" >/dev/null
touch "$HOME/fake-exit-at-once"
out=$(errof on "$idr"); rm -f "$HOME/fake-exit-at-once"
seen 'claude exited 3 ' <<<"$out" && ok "through bash: claude's own exit code comes back (exit 3 at once: said)" || bad "through bash: claude's own exit code comes back (exit 3 at once: said)" "exit at once: $out"
asctl off "$idr" >/dev/null 2>&1
# The user's shell, as a pane has it: tmux sets SHELL there from its default-shell option. Not a
# bash (dash, ENV naming the rc file): claude starts as is.
tm set -g default-shell /bin/dash || stop "default-shell dash"
ENV="$HOME/.bashrc" asctl on "$idr" >/dev/null; pr=$(claude_now "rcw-$idr")
[ -n "$pr" ] && envof "$pr" SHELL=/bin/dash && ! envof "$pr" ASC_RC_SEEN=yes && [ "$(readlink "/proc/$pr/cwd")" = "$HOME/rcw" ] \
	&& ok "shell dash: claude started as is, no rc file read" || bad "shell dash: claude started as is, no rc file read" "shell dash: pid ${pr:-none} $(tr '\0' ' ' < "/proc/$pr/environ" 2>&1 | grep -oE '(ASC_RC_SEEN|SHELL)=[^ ]*')"
asctl off "$idr" >/dev/null
# A bash gone since (tmux itself falls back to /bin/sh then; asctl-wrap run here by hand): as is.
mkdir -p "$HOME/gone"; rm -f "$T/gone.out"
(cd "$HOME/rcw" && SHELL="$HOME/gone/bash" "$REPO/bin/asctl-wrap" "$T/gone.exit" sh -c 'echo "${ASC_RC_SEEN:-none} $PWD" > "$1"' sh "$T/gone.out" </dev/null >/dev/null 2>&1)
[ "$(cat "$T/gone.out" 2>&1)" = "none $HOME/rcw" ] && [ "$(cut -d' ' -f1 "$T/gone.exit" 2>&1)" = 0 ] \
	&& ok "shell a bash that is gone: claude started as is, no rc file read" || bad "shell a bash that is gone: claude started as is, no rc file read" "gone bash: $(cat "$T/gone.out" "$T/gone.exit" 2>&1)"
tm set -gu default-shell; rm -rf "$HOME/gone" "$HOME/.bashrc"; asctl forget "$idr" >/dev/null
}

case_tmux_silent() {
echo "== a tmux that does not answer"
server_up
# First what tmux says with a server but no session, or no such session: none, not an error
Q3="asc-empty-$$"
tmux -L "$Q3" -f /dev/null start-server \; set -g exit-empty off || stop "a tmux server with no session"
qe() { ASC_TMUX_SOCKET=$Q3 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import tmuxctl
sys.exit(0 if tmuxctl.has_session("x") is False and len(tmuxctl.panes()) == int(sys.argv[2]) and tmuxctl.panes("x") == [] and tmuxctl.server_pid() else 1)' "$REPO" "$1"; }
qe 0 && ok "tmuxctl: a server with no session: no session, no panes" || bad "tmuxctl: a server with no session: no session, no panes" "$(qe 0 2>&1)"
tmux -L "$Q3" -f /dev/null new-session -d -s a -- sleep 600 || stop "a session on that server"
qe 1 && ok "tmuxctl: another session there: still no session x, no panes of it" || bad "tmuxctl: another session there: still no session x, no panes of it" "$(qe 1 2>&1)"
timeout -k 2 10 tmux -L "$Q3" -f /dev/null kill-server; rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$Q3"
Q="asc-silent-$$" Q2="asc-stale-$$"
QS="${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$Q" QS2="${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$Q2"
python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(8)
while True: s.accept()[0].close()' "$QS" & qp=$!
# shellcheck disable=SC2329  # run only through poll
silent_up() { [ -S "$QS" ]; }
poll 5 silent_up || stop "a tmux socket that hangs up"
S1=cccccccc-0000-4000-8000-000000000001
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$S1" > "$(tnew "$S1" "$W")"
asctl fav "$S1" --name quiet >/dev/null || stop "a favorite for the silent tmux"
idq=$(jq -r --arg s "$S1" '.entries[] | select(.session_id == $s) | .id4' "$REG")
q() { ASC_TMUX_SOCKET=$Q "$REPO/bin/asctl" "$@"; }
SC="$HOME/systemctl.log"; rm -f "$SC"
out=$(q list 2>&1); r=$?
[ "$r" = 1 ] && seen 'tmux did not answer: server exited unexpectedly' <<<"$out" && ! seen quiet <<<"$out" \
	&& ok "list: tmux not answering said, nothing listed as off" || bad "list: tmux not answering said, nothing listed as off" "list: $r $out"
out=$(q on "$idq" 2>&1); r=$?
[ "$r" = 1 ] && seen 'tmux did not answer' <<<"$out" && [ ! -e "$SC" ] && last refused | seen '"on: tmux did not answer: server exited unexpectedly"' \
	&& ok "on: refused and logged, asctl-tmux.service not started" || bad "on: refused and logged, asctl-tmux.service not started" "on: $r $out / $(cat "$SC" 2>/dev/null) / $(last refused)"
out=$(q tmux-server 2>&1); r=$?
[ "$r" = 1 ] && seen 'tmux did not answer' <<<"$out" && ! seen started <<<"$out" \
	&& ok "tmux-server: no server started over one that does not answer" || bad "tmux-server: no server started over one that does not answer" "tmux-server: $r $out"
mkdir -p "$HOME/qnew"; n0=$(jqe '.entries | length') e0=$(evn new)
out=$(q new "$HOME/qnew" --name qnew 2>&1); r=$?
[ "$r" = 1 ] && seen 'tmux did not answer' <<<"$out" && [ "$(jqe '.entries | length')" = "$n0" ] && [ "$(evn new)" = "$e0" ] \
	&& ok "new: refused before any favorite is made" || bad "new: refused before any favorite is made" "new: $r $out / $(jqe '.entries | length') entries, $n0 before / $(last new)"
# Each tmux reader: "no server" and "no such session" only when tmux says so, else NoAnswer
ASC_TMUX_SOCKET=$Q python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import tmuxctl
for f in (tmuxctl.server_pid, tmuxctl.sessions, tmuxctl.panes, lambda: tmuxctl.has_session("x"), lambda: tmuxctl.panes("x")):
    try:
        f(); sys.exit(1)
    except tmuxctl.NoAnswer:
        pass
sys.exit(0 if tmuxctl.panes("x", strict=True) is None else 1)' "$REPO" \
	&& ok "tmuxctl: each reader raises NoAnswer when tmux does not answer" || bad "tmuxctl: each reader raises NoAnswer when tmux does not answer" "a reader took it for no server"
said() { jq -s '[.[] | select(.kind == "failed" and (.text | startswith("watch: tmux did not answer")))] | length' "$SD/events.jsonl"; }
f0=$(said)
ASC_TMUX_SOCKET=$Q ASC_BY=watch "$REPO/bin/asctl" watch; r1=$?
ASC_TMUX_SOCKET=$Q ASC_BY=watch "$REPO/bin/asctl" watch; r2=$?
[ "$r1 $r2" = "0 0" ] && [ "$(said)" = $((f0 + 1)) ] && last failed | seen '"watch: tmux did not answer: server exited unexpectedly; nothing done this run"' \
	&& ok "watch: tmux not answering: nothing done, said once" || bad "watch: tmux not answering: nothing done, said once" "watch: $r1 $r2, said $(($(said) - f0)) times: $(last failed)"
watch
ASC_TMUX_SOCKET=$Q ASC_BY=watch "$REPO/bin/asctl" watch
[ "$(said)" = $((f0 + 2)) ] && ok "watch: said again once tmux answered in between" || bad "watch: said again once tmux answered in between" "said $(($(said) - f0)) times"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(resurrect=True, want_on=True)' "$REPO" "$idq" || stop "the favorite set to come back at boot"
out=$(ASC_TMUX_SOCKET=$Q "$REPO/bin/asctl" boot --wait 0 --net-wait 0 2>&1); r=$?
[ "$r" = 1 ] && [ ! -e "$SC" ] && last failed | seen '"boot: tmux did not answer: server exited unexpectedly"' \
	&& ok "boot: tmux not answering logged, asctl-tmux.service not started" || bad "boot: tmux not answering logged, asctl-tmux.service not started" "boot: $r $out / $(cat "$SC" 2>/dev/null) / $(last failed)"
kill "$qp"; wait "$qp" 2>/dev/null; rm -f "$QS"
# A socket left by a server that ended refuses: no server, as before
python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$QS2" || stop "a socket left by a server that ended"
ASC_TMUX_SOCKET=$Q2 "$REPO/bin/asctl" list >/dev/null 2>"$T/err" && ok "list: a socket that refuses is no server" || bad "list: a socket that refuses is no server" "list: $(cat "$T/err")"
rm -f "$QS2"
# A server that hangs: 5 s, then said
srv=$(tm display -p '#{pid}'); kill -STOP "$srv"
out=$(asctl list 2>&1); r=$?
kill -CONT "$srv"
[ "$r" = 1 ] && seen 'tmux did not answer: no answer in 5 s' <<<"$out" && ok "list: a server that hangs is said, not taken for none" || bad "list: a server that hangs is said, not taken for none" "list: $r $out"
asctl forget "$idq" >/dev/null
}

# A past conversation's folder: the one it was started in, the folder Claude Code keeps its
# transcript in being named after it (asc/past.py project_name, start_folder); asctl fav --cwd
# when that is not known or gone, asctl cwd for a favorite's folder while it is off.
case_start_folder() {
echo "== a past conversation's folder: the one it was started in"
python3 -I - "$REPO" <<'PY' && ok "project_name and start_folder: Claude Code's rule; a subfolder, a move, a name two folders share, none" || bad "project_name and start_folder: Claude Code's rule; a subfolder, a move, a name two folders share, none" "see above"
import sys
sys.path.insert(0, sys.argv[1]); from asc import past
pn, sf = past.project_name, past.start_folder
assert pn("/data/u/my_app.v2") == "-data-u-my-app-v2", pn("/data/u/my_app.v2")
assert pn("/tmp/\U0001F600\u65e5") == "-tmp----", pn("/tmp/\U0001F600\u65e5")  # an emoji is two UTF-16 units
c199 = "/" + "c" * 199
assert pn(c199) == "-" + "c" * 199, pn(c199)  # 200: no hash yet
long = "/data/a/" + "b" * 300
assert pn(long) == "-data-a-" + "b" * 192 + "-d282zg", pn(long)[190:]  # Claude Code 2.1.332's own name for it
k = pn("/data/u/app")
assert sf(["/data/u/app/tests", "/data/u/app"], k) == "/data/u/app"  # its shell went into tests/
assert sf(["/data/u/app/tests/unit"], k) == "/data/u/app"  # only a subfolder read: the folder above it
assert sf(["/data/u/new/app", "/data/u/app"], pn("/data/u/new/app")) == "/data/u/new/app"  # moved
assert sf(["/data/u/a/b/x", "/data/u/a-b"], pn("/data/u/a-b")) == "/data/u/a-b"  # a record's own folder before one above
assert sf(["/srv/other", "relative/data/u/app"], k) == "" and sf([], k) == ""  # none: not known, never a guess
assert sf([" data/u/app"], k) == "", sf([" data/u/app"], k)  # not a path from /, though written the same: never
PY
H="$HOME/sf"; mkdir -p "$H/app/tests" "$H/new" "$H/.hidden" "$H/a-b" "$H/a/b"
tline() { printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$2" "$1"; }
# moved from a folder now gone, then its shell went into tests/: the folder it was last started in
F1=cccccccc-dddd-4eee-8fff-000000000001
{ tline "$F1" "$H/gone"; tline "$F1" "$H/app"; tline "$F1" "$H/app/tests"; } > "$(tnew "$F1" "$H/app")"
asctl fav "$F1" --name sfa >/dev/null; id1=$(jq -r --arg s "$F1" '.entries[] | select(.session_id == $s) | .id4' "$REG")
[ "$(jqe ".entries[\"$id1\"].cwd")" = "$H/app" ] && ok "fav: the folder it was started in, not an older one or a subfolder its shell went to" || bad "fav: the folder it was started in, not an older one or a subfolder its shell went to" "cwd: $(jqe ".entries[\"$id1\"].cwd")"
# two folders with the same name in Claude Code's way of writing it: the newest record's
F5=cccccccc-dddd-4eee-8fff-000000000005
{ tline "$F5" "$H/a-b"; tline "$F5" "$H/a/b"; } > "$(tnew "$F5" "$H/a-b")"
asctl fav "$F5" --name sfe >/dev/null
[ "$(jq -r --arg s "$F5" '.entries[] | select(.session_id == $s) | .cwd' "$REG")" = "$H/a/b" ] && ok "fav: of two folders whose names Claude Code writes the same, the newest record's" || bad "fav: of two folders whose names Claude Code writes the same, the newest record's" "cwd: $(jq -r --arg s "$F5" '.entries[] | select(.session_id == $s) | .cwd' "$REG")"
# kept where no folder of its records is named: not known; --cwd gives it, checked as for new
F2=cccccccc-dddd-4eee-8fff-000000000002
mkdir -p "$HOME/.claude/projects/-x"; tline "$F2" "$H/app" > "$HOME/.claude/projects/-x/$F2.jsonl"
out=$(errof fav "$F2")
seen -F "the folder conversation $F2 was started in is not known" <<<"$out" && seen -F "asctl fav $F2 --cwd FOLDER" <<<"$out" && ! jq -e --arg s "$F2" 'any(.entries[]; .session_id == $s)' "$REG" >/dev/null \
	&& ok "fav: its folder not known: refused, the command to give it named, nothing stored" || bad "fav: its folder not known: refused, the command to give it named, nothing stored" "fav: $out"
out=$(errof fav "$F2" --cwd "$H/.hidden")
seen 'hidden folder' <<<"$out" && ! jq -e --arg s "$F2" 'any(.entries[]; .session_id == $s)' "$REG" >/dev/null && ok "fav --cwd: checked as for new (a hidden folder refused)" || bad "fav --cwd: checked as for new (a hidden folder refused)" "fav --cwd hidden: $out"
asctl fav "$F2" --cwd "$H/new" --name sfb >/dev/null && [ "$(jq -r --arg s "$F2" '.entries[] | select(.session_id == $s) | .cwd' "$REG")" = "$H/new" ] \
	&& ok "fav --cwd: the folder given is stored" || bad "fav --cwd: the folder given is stored" "fav --cwd: $(jq -c --arg s "$F2" '.entries[] | select(.session_id == $s)' "$REG")"
# started in a folder that is gone: refused, the same command named
F3=cccccccc-dddd-4eee-8fff-000000000003
tline "$F3" "$H/gone" > "$(tnew "$F3" "$H/gone")"
out=$(errof fav "$F3")
seen -F "conversation $F3 was started in $H/gone, which no longer exists: asctl fav $F3 --cwd FOLDER" <<<"$out" && ! jq -e --arg s "$F3" 'any(.entries[]; .session_id == $s)' "$REG" >/dev/null \
	&& ok "fav: its folder gone: refused, the command to give another named" || bad "fav: its folder gone: refused, the command to give another named" "fav: $out"
# two copies after a move (the older one sorts first): the one written last
F4=cccccccc-dddd-4eee-8fff-000000000004
t4=$(tnew "$F4" "$H/app"); tline "$F4" "$H/app" > "$t4"
d4="$HOME/.claude/projects/$(printf '%s' "$H/aold" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$d4"
tline "$F4" "$H/aold" > "$d4/$F4.jsonl"; touch -d '1 hour ago' "$d4/$F4.jsonl"
asctl fav "$F4" --name sfd >/dev/null && [ "$(jq -r --arg s "$F4" '.entries[] | select(.session_id == $s) | .cwd' "$REG")" = "$H/app" ] \
	&& ok "fav: of two copies of a transcript, the one written last" || bad "fav: of two copies of a transcript, the one written last" "cwd: $(jq -r --arg s "$F4" '.entries[] | select(.session_id == $s) | .cwd' "$REG")"
echo "== asctl cwd: a favorite's folder, only while off"
asctl cwd "$id1" "$H/new" >/dev/null && [ "$(jqe ".entries[\"$id1\"].cwd")" = "$H/new" ] && jq -e -s --arg i "$id1" 'any(.kind == "cwd" and .id4 == $i)' "$HOME/.local/state/agent-session-control/events.jsonl" >/dev/null \
	&& ok "cwd: changed while off, and logged" || bad "cwd: changed while off, and logged" "cwd: $(jqe ".entries[\"$id1\"].cwd")"
out=$(errof cwd "$id1" /tmp)
seen 'not in your home folder' <<<"$out" && [ "$(jqe ".entries[\"$id1\"].cwd")" = "$H/new" ] && ok "cwd: checked as for new (outside the home refused, nothing changed)" || bad "cwd: checked as for new (outside the home refused, nothing changed)" "cwd /tmp: $out"
server_up; tm new-session -d -s "sfa-$id1" -- sleep 300
out=$(errof cwd "$id1" "$H/app")
seen 'its folder changes only while it is off' <<<"$out" && [ "$(jqe ".entries[\"$id1\"].cwd")" = "$H/new" ] && ok "cwd: refused while it is not off (its tmux session up)" || bad "cwd: refused while it is not off (its tmux session up)" "cwd while up: $out"
tm kill-session -t "=sfa-$id1"
rmdir "$H/new"
out=$(errof on "$id1")
seen -F "folder $H/new does not exist (asctl cwd $id1 FOLDER gives it another)" <<<"$out" && ok "on: its folder gone: refused, the command to give another named" || bad "on: its folder gone: refused, the command to give another named" "on: $out"
for x in $(jq -r '.entries[] | select(.session_id | startswith("cccccccc-")) | .id4' "$REG"); do asctl forget "$x" >/dev/null; done
rm -f "$HOME"/.claude/projects/*/cccccccc-dddd-4eee-8fff-00000000000?.jsonl; rm -rf "$H"
}

case_exit_off() {
echo "== an end in its pane (exit 0) taken for an Off; a tmux session closed not by asctl"
server_up
H="$HOME/xo"; mkdir -p "$H"
X1=cccccccc-dddd-4eee-8fff-000000000011
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$H" "$X1" > "$(tnew "$X1" "$H")"
asctl fav "$X1" --name xo >/dev/null || stop "a favorite for exit_off"
ix=$(jq -r --arg s "$X1" '.entries[] | select(.session_id == $s) | .id4' "$REG")
B=$(cat /proc/sys/kernel/random/boot_id); now=$(date +%s)
# wanted on since <last_on>, as On leaves it
won() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(want_on=True, last_on=int(sys.argv[3]))' "$REPO" "$ix" "$1"; }
# its last Off at <when>, well before the looks below (a tie with a look is never logged)
loff() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]].update(last_off=int(sys.argv[3]))' "$REPO" "$ix" "$1"; }
mkdir -p "$SD/exit"; rec() { printf '%s\n' "$*" > "$SD/exit/$ix" || stop "an exit record"; }
wanted() { jqe ".entries[\"$ix\"].want_on"; }
offs() { jq -s --arg i "$ix" '[.[] | select(.kind == "off" and .id4 == $i and .by == "watch")] | length' "$SD/events.jsonl"; }
closed() { jq -s --arg i "$ix" '[.[] | select(.kind == "closed" and .id4 == $i and .by == "watch")] | length' "$SD/events.jsonl"; }
xup() { tm new-session -d -s "xo-$ix" -- sleep 300 || stop "its tmux session"; }
xup; won $((now - 100))
rec 0 "$now" other-boot 1; watch
[ "$(wanted)" = true ] && [ "$(offs)" = 0 ] && ok "exit 0 of another boot: not taken for an Off" || bad "exit 0 of another boot: not taken for an Off" "other boot: want_on $(wanted), $(last off)"
: > "$HOME/xo-noboot"; rec 0 "$now"; ASC_BOOT_ID="$HOME/xo-noboot" watch
[ "$(wanted)" = true ] && [ "$(offs)" = 0 ] && ok "exit 0 with no boot id: not taken for an Off" || bad "exit 0 with no boot id: not taken for an Off" "no boot id: want_on $(wanted), $(last off)"
rec 0 $((now - 100)) "$B" 1; watch
[ "$(wanted)" = true ] && [ "$(offs)" = 0 ] && ok "exit 0 at the second of its last On: not taken for an Off" || bad "exit 0 at the second of its last On: not taken for an Off" "at last_on: want_on $(wanted), $(last off)"
rec 143 "$now" "$B" 1; watch
[ "$(wanted)" = true ] && [ "$(offs)" = 0 ] && ok "exit 143 (a signal) in this boot: not taken for an Off" || bad "exit 143 (a signal) in this boot: not taken for an Off" "143: want_on $(wanted), $(last off)"
rec 0 $((now - 50)) "$B" "$(tm list-panes -s -t "=xo-$ix" -F '#{pane_pid}')"; watch  # its own pane's record, as the list shows only that
[ "$(wanted)" = false ] && [ "$(jqe ".entries[\"$ix\"].last_off")" = $((now - 50)) ] && [ "$(offs)" = 1 ] \
	&& last off | jq -r .text | seen -xF "its claude was ended in its pane (exit 0: /exit or Ctrl-C), not by asctl: no longer wanted on" \
	&& asctl list | seen -E "^$ix  xo-$ix +tmux up, claude ended \(0\)" \
	&& ok "exit 0 in this boot after its last On: an Off (when it ended), logged; its tmux session left up" || bad "exit 0 in this boot after its last On: an Off (when it ended), logged; its tmux session left up" "want_on $(wanted), last_off $(jqe ".entries[\"$ix\"].last_off"), $(last off) / $(asctl list)"
watch; [ "$(offs)" = 1 ] && ok "taken for an Off once" || bad "taken for an Off once" "offs: $(offs)"
tm kill-session -t "=xo-$ix"; watch
[ "$(closed)" = 1 ] && jq -s -r --arg i "$ix" '[.[] | select(.kind == "closed" and .id4 == $i)] | last | .text' "$SD/events.jsonl" | seen -F "its tmux session xo-$ix closed, not by asctl" \
	&& ok "its tmux session closed by someone else: logged" || bad "its tmux session closed by someone else: logged" "closed: $(last closed)"
watch; [ "$(closed)" = 1 ] && ok "a closed session: logged once" || bad "a closed session: logged once" "closed: $(closed)"
xup; watch; asctl off "$ix" --force >/dev/null; watch
[ "$(closed)" = 1 ] && ! tm has-session -t "=xo-$ix" 2>/dev/null && ok "closed by Off: not logged as closed" || bad "closed by Off: not logged as closed" "closed: $(closed) / $(last off)"
loff $((now - 200)); xup; watch; tm kill-session -t "=xo-$ix"; printf 'another\n' > "$HOME/other-boot"; ASC_BOOT_ID="$HOME/other-boot" watch; watch
[ "$(closed)" = 1 ] && ok "a session seen up in another boot: not logged as closed" || bad "a session seen up in another boot: not logged as closed" "closed: $(closed)"
# the tmux server gone (the shell of its last session ended): both still seen
xup; won $((now - 100)); loff $((now - 200)); rm -f "$SD/exit/$ix"; watch; rec 0 $((now - 50)) "$B" 1; tm kill-server; watch
[ "$(wanted)" = false ] && [ "$(offs)" = 2 ] && [ "$(closed)" = 2 ] && ok "no tmux server: an exit 0 taken for an Off, its session logged as closed" || bad "no tmux server: an exit 0 taken for an Off, its session logged as closed" "no server: want_on $(wanted), offs $(offs), closed $(closed)"
ASC_BY=boot python3 -I - "$REPO" "$ix" <<'PY' && ok "boot: one a person ended in its pane in this boot is turned off, not started" || bad "boot: one a person ended in its pane in this boot is turned off, not started" "see above"
import sys, time
sys.path.insert(0, sys.argv[1]); from asc import boot, cli, events, memory, registry
id4, now = sys.argv[2], int(time.time())
with registry.changing() as d: d["entries"][id4].update(want_on=True, last_on=now - 100)
open(cli.exit_file(id4), "w").write(f"0 {now} {memory.boot_id()} 1\n")
started = []
assert boot._start(registry.find(registry.load(), id4), started) is None and started == [], started
x = registry.find(registry.load(), id4)
assert x["want_on"] is False and x["last_off"] == now, x
r = [r for r in events.read(limit=10000) if r["kind"] == "off" and r.get("id4") == id4][0]  # newest first
assert r["by"] == "boot" and r["text"].startswith("its claude was ended in its pane"), r
PY
python3 -I - "$REPO" "$ix" <<'PY' && ok "an Off for an end in its pane only if want_on and last_on are still what was read" || bad "an Off for an end in its pane only if want_on and last_on are still what was read" "see above"
import sys, time
sys.path.insert(0, sys.argv[1]); from asc import cli, memory, registry
id4, now = sys.argv[2], int(time.time())
with registry.changing() as d: d["entries"][id4].update(want_on=True, last_on=now - 100)
open(cli.exit_file(id4), "w").write(f"0 {now} {memory.boot_id()} 1\n")
e = registry.find(registry.load(), id4)
with registry.changing() as d: d["entries"][id4]["last_on"] = now - 99  # an On between the read and the change
assert cli.off_if_ended_in_pane(e) is False and registry.find(registry.load(), id4)["want_on"] is True
e = registry.find(registry.load(), id4)
assert cli.off_if_ended_in_pane(e) is True and e["want_on"] is False and registry.find(registry.load(), id4)["want_on"] is False
PY
asctl forget "$ix" >/dev/null; rm -f "$SD/exit/$ix" "$HOME/other-boot" "$HOME/xo-noboot" "$(tfile "$X1")"; rm -rf "$H"
}

case_rc_title() {
echo "== claude.ai's title claimed only when claude's log of its remote control confirms it; rc renew"
server_up
RT=cccccccc-dddd-4eee-8fff-000000000021
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$RT" > "$(tnew "$RT" "$W")"
asctl fav "$RT" --name rct >/dev/null || stop "a favorite for rc_title"
ir=$(jq -r --arg s "$RT" '.entries[] | select(.session_id == $s) | .id4' "$REG")
asctl rc "$ir" on >/dev/null || stop "rc on for rc_title"
LOG="$SD/rc/$ir/debug.log"
mkdir -p "$SD/rc/$ir"; echo "a line of the claude before" > "$LOG"
brid() { jq -r '.bridgeSessionId // ""' "$HOME/.claude/sessions/$1.json"; }
asctl on "$ir" >/dev/null; cr=$(claude_in "rct-$ir") || stop "a claude for rc_title"
lastargs | seen -F -- "--remote-control rct-$ir --debug=bridge --debug-file $LOG" && ! seen -F "the claude before" "$LOG" \
	&& ok "every start: claude's log of its remote control (only those lines), in asctl's folder, cleared first" || bad "every start: claude's log of its remote control (only those lines), in asctl's folder, cleared first" "args: $(lastargs) / $(cat "$LOG" 2>&1)"
out=$(asctl rename "$ir" rcb 2>&1)
[ "$out" = "renamed to rcb-$ir, claude and its claude.ai title too" ] && [ "$(sname "$cr")" = "rcb-$ir" ] \
	&& ok "rename, its claude.ai title confirmed by claude's log: said" || bad "rename, its claude.ai title confirmed by claude's log: said" "rename: $out / $(cat "$LOG")"
python3 -I - "$REPO" "$ir" "$cr" <<'PY' && ok "title_landed: only a success after a title sent, both after the rename began; not from a claude without the log; rc off" || bad "title_landed: only a success after a title sent, both after the rename began; not from a claude without the log; rc off" "see above"
import os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli, registry
e = registry.find(registry.load(), sys.argv[2]); s = {"pid": int(sys.argv[3])}
path = cli.rc_log(e["id4"]); sent = cli.TITLE_SENT.decode() + "cse_x\n"; okl = cli.TITLE_OK.decode() + "\n"
def at(text):
    with open(path, "w") as f: f.write(text)
    return os.path.getsize(path)
def after(text):
    with open(path, "a") as f: f.write(text)
land = lambda a: cli.title_landed(e, s, a, wait=0.3)
a = at(""); after(sent + okl); assert land(a) == "", land(a)
a = at(sent + okl); assert land(a).startswith("claude's log of its remote control shows no success"), "an older success counted"
a = at(""); after(sent); assert land(a).startswith("claude's log"), "a title sent with no success counted"
a = at(""); after(okl); assert land(a).startswith("claude's log"), "a success with no title sent counted"
a = at(sent); after(okl); assert land(a).startswith("claude's log"), "a title sent before the rename counted"
me = {"pid": os.getpid()}
cli.rclive.session = lambda pid: {"rc": True}
assert cli.title_landed(e, me, 0, wait=0.3).startswith("its claude was started without asctl's log"), "a claude without the log"
cli.rclive.session = lambda pid: {"rc": False}
assert cli.title_landed(e, s, 0, wait=0.3) == "its remote control is off"
PY
b0=$(brid "$cr")
out=$(asctl rc "$ir" renew 2>&1); b1=$(brid "$cr")
[ "$out" = "rcb-$ir: rc renewed: a new claude.ai session, title 'rcb-$ir' (the old one ended)" ] && [ -n "$b1" ] && [ "$b1" != "$b0" ] \
	&& seen "pid=$cr rc: disconnected" "$HOME/claude-args.log" && [ "$(grep -c "pid=$cr line: /remote-control$" "$HOME/claude-args.log")" = 2 ] && ! seen 'message: ' "$HOME/claude-args.log" \
	&& last rc | jq -r .text | seen -F "rc renewed" \
	&& ok "rc renew: rc off, then on (/remote-control alone, claude.ai takes claude's name): a new claude.ai session, the same claude" || bad "rc renew: rc off, then on (/remote-control alone, claude.ai takes claude's name): a new claude.ai session, the same claude" "renew: $out / $b0 -> $b1 / $(grep "pid=$cr" "$HOME/claude-args.log")"
touch "$HOME/fake-rc-same"
o=$(errof rc "$ir" renew)
[ "$o" = "asctl: rcb-$ir: rc renew: its remote control is on again, but on the same claude.ai session; check claude.ai" ] && [ "$(brid "$cr")" = "$b1" ] \
	&& ok "rc renew that comes back on the same claude.ai session: said, not taken for a new one" || bad "rc renew that comes back on the same claude.ai session: said, not taken for a new one" "renew same: $o"
rm -f "$HOME/fake-rc-same"
python3 -I - "$REPO" "$ir" <<'PY' && ok "the watcher's rename: its claude.ai title not claimed when not confirmed" || bad "the watcher's rename: its claude.ai title not claimed when not confirmed" "see above"
import sys
sys.path.insert(0, sys.argv[1]); from asc import cli, events, registry, watch
id4 = sys.argv[2]
with registry.changing() as d: d["entries"][id4]["rename_pending"] = d["entries"][id4]["tmux"]
e = registry.find(registry.load(), id4)
watch.rclive.guard = lambda s: None
watch.cli.rename_live = lambda e, s, n: (None, "claude's log of its remote control shows no success in 10 s")
watch._pending_rename({"rename_tries": {}}, e, {"pid": 1, "name": "x"})
r = events.read(id4, 5)[0]
assert r["kind"] == "rename" and r["text"] == (f"claude took the name {e['tmux']} now that it is idle; its claude.ai title not confirmed: claude's log "
    f"of its remote control shows no success in 10 s (asctl rc {id4} renew gives it a new claude.ai session with that title)"), r
assert registry.find(registry.load(), id4)["rename_pending"] is None
PY
touch "$HOME/fake-busy"; flagged
o=$(errof rc "$ir" renew)
[ "$o" = "asctl: rcb-$ir: rc renew: claude is busy; nothing was changed" ] && [ "$(brid "$cr")" = "$b1" ] \
	&& ok "rc renew while claude works: refused, nothing typed" || bad "rc renew while claude works: refused, nothing typed" "renew busy: $o"
rm -f "$HOME/fake-busy"; flagged
o=$(errof rc "$ir" renew --title x)
seen -F "rc renew takes no --title or --next-start" <<<"$o" && ok "rc renew takes no title (it uses its own)" || bad "rc renew takes no title (it uses its own)" "renew --title: $o"
asctl rc "$ir" on --title "Other chat" --next-start >/dev/null
b2=$(brid "$cr"); out=$(asctl rc "$ir" renew 2>&1); b3=$(brid "$cr")
[ "$out" = "rcb-$ir: rc renewed: a new claude.ai session (the old one ended); claude.ai's title is its claude's own name 'rcb-$ir' until its next start, which sets 'Other chat' (asctl restart $ir)" ] \
	&& [ -n "$b3" ] && [ "$b3" != "$b2" ] && ! seen 'message: ' "$HOME/claude-args.log" \
	&& ok "rc renew, a title other than claude's name: a new claude.ai session, claude.ai's title said as claude's name until its next start" || bad "rc renew, a title other than claude's name: a new claude.ai session, claude.ai's title said as claude's name until its next start" "renew, other title: $out / $b2 -> $b3"
asctl rc "$ir" on --title "rcb-$ir" --next-start >/dev/null
asctl rc "$ir" off >/dev/null
o=$(errof rc "$ir" renew)
[ "$o" = "asctl: rcb-$ir: its remote control is not live; nothing was done (asctl rc $ir on)" ] && [ -z "$(brid "$cr")" ] \
	&& ok "rc renew with its remote control off: refused" || bad "rc renew with its remote control off: refused" "renew rc off: $o"
asctl off "$ir" --force >/dev/null
o=$(errof rc "$ir" renew)
[ "$o" = "asctl: rcb-$ir: no claude of it runs in its tmux session; nothing was done" ] && ok "rc renew with no claude running: refused" || bad "rc renew with no claude running: refused" "renew off: $o"
# Last, the two checks that wait out the 10 s (a mutant stops at its own check: the others do not wait).
# Claude's log first holds a success (its start's title), which a rename that fails must not count.
asctl rc "$ir" on >/dev/null; asctl on "$ir" >/dev/null; cr=$(claude_in "rcb-$ir") || stop "rcb-<id> again"
touch "$HOME/fake-title-fail"
out=$(asctl rename "$ir" rcc 2>&1)
[ "$out" = "renamed to rcc-$ir, claude too; its claude.ai title not confirmed: claude's log of its remote control shows no success in 10 s (asctl rc $ir renew gives it a new claude.ai session with that title)" ] \
	&& [ "$(sname "$cr")" = "rcc-$ir" ] && last rename | jq -r .text | seen -F "its claude.ai title not confirmed" \
	&& ok "rename, claude.ai not confirming the title: claude has the name, the title not claimed, renew named" || bad "rename, claude.ai not confirming the title: claude has the name, the title not claimed, renew named" "rename: $out / $(cat "$LOG")"
asctl off "$ir" --force >/dev/null
o=$(asctl on "$ir" 2>&1); cr=$(claude_in "rcc-$ir") || stop "rcc-<id> for the start check"
rm -f "$HOME/fake-title-fail"
[ "$o" = "rcc-$ir: its claude.ai title not confirmed: claude's log of its remote control shows no success in 10 s (asctl rc $ir renew gives it a new claude.ai session with that title)
on: rcc-$ir (claude $cr, session $RT)" ] && [ "$(jq -r --arg i "$ir" '.entries[$i].rename_pending' "$REG")" = null ] \
	&& ok "a start whose name claude.ai does not confirm as its title: said, not owed again" || bad "a start whose name claude.ai does not confirm as its title: said, not owed again" "on: $o"
asctl off "$ir" --force >/dev/null
asctl forget "$ir" >/dev/null; rm -f "$(tfile "$RT")"; rm -rf "${SD:?}/rc/$ir"
}

case_marks() {
echo "== Starting, Stopping and Restarting: shown only while asctl's own On, Off, restart or trust runs"
server_up
MK=cccccccc-dddd-4eee-8fff-000000000031
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$MK" > "$(tnew "$MK" "$W")"
asctl fav "$MK" --name mk >/dev/null || stop "a favorite for marks"
im=$(jq -r --arg s "$MK" '.entries[] | select(.session_id == $s) | .id4' "$REG")
# What asctl list shows as the state of favorite ID, now.
stateof() { asctl list | sed -nE "s/^$1  [^ ]+ +(.*[^ ]) +mode=.*/\1/p"; }
# The states of favorite ID while CMD... runs, one look every 0.1 s (poll, at most 60 s), each
# change once, in $T/mk-states (every look in $T/mk-raw, the last one after CMD ended; CMD's
# output in $T/mk-out).
# shellcheck disable=SC2329  # run only through poll
mk_look() { stateof "$mk_id" >> "$T/mk-states"; ! kill -0 "$mk_p" 2>/dev/null; }
during() {
	mk_id=$1; shift; : > "$T/mk-states"; "$@" > "$T/mk-out" 2>&1 & mk_p=$!
	poll 60 mk_look || stop "an action of marks ended within 60 s"
	wait "$mk_p"; cp "$T/mk-states" "$T/mk-raw"; uniq "$T/mk-raw" > "$T/mk-states"
}
states() { paste -sd '|' "$T/mk-states"; }
printf '3\n' > "$HOME/fake-slow-start"; : > "$HOME/fake-slow-term"
during "$im" asctl on "$im"; cm=$(claude_in "mk-$im") || stop "a claude for marks"
seen -x starting "$T/mk-states" && ! seen -E "tmux up|ended|waiting" "$T/mk-states" && [ "$(stateof "$im")" = on ] \
	&& ok "On: starting until its claude is up, never ended" || bad "On: starting until its claude is up, never ended" "on: $(states)"
during "$im" asctl off "$im"
seen -x stopping "$T/mk-states" && ! seen -E "tmux up|ended" "$T/mk-states" && [ "$(stateof "$im")" = off ] && ! [ -e "$SD/mark/$im" ] \
	&& ok "Off: stopping while its claude ends (its session file gone first), never ended by a signal; the marker gone after" || bad "Off: stopping while its claude ends (its session file gone first), never ended by a signal; the marker gone after" "off: $(states)"
asctl on "$im" >/dev/null; cm=$(claude_in "mk-$im") || stop "mk-<id> on again"
during "$im" asctl restart "$im"; cn=$(claude_in "mk-$im") || stop "mk-<id> after its restart"
seen -x restarting "$T/mk-states" && ! seen -E "^(starting|stopping)$|tmux up|ended" "$T/mk-states" && [ "$cn" != "$cm" ] \
	&& ok "restart: restarting from start to end, never stopping then starting or ended; its own marker changes nothing it does" || bad "restart: restarting from start to end, never stopping then starting or ended; its own marker changes nothing it does" "restart: $(states) / $cm -> $cn / $(cat "$T/mk-out")"
rm -f "$HOME/fake-slow-start" "$HOME/fake-slow-term"
kill -TERM "$cn"; poll_gone 5 claude_now "mk-$im" >/dev/null || stop "the claude of marks ended by a signal"
asctl list | seen -E "^$im  mk-$im +ended by a signal \(143\), tmux up " \
	&& ok "a claude ended by a signal while no action runs: ended by a signal, never stopping" || bad "a claude ended by a signal while no action runs: ended by a signal, never stopping" "list: $(asctl list)"
printf '143 %s %s 1\n' "$(date +%s)" "$(cat /proc/sys/kernel/random/boot_id)" > "$SD/exit/$im"
asctl list | seen -E "^$im  mk-$im +tmux up, claude ended +mode=" \
	&& ok "an exit record a pane no longer in its session wrote: not shown (a restart's old pane writes late)" || bad "an exit record a pane no longer in its session wrote: not shown (a restart's old pane writes late)" "list: $(asctl list)"
asctl off "$im" >/dev/null
python3 -I - "$REPO" "$im" <<'PY' && ok "a marker counts only while its asctl runs (its pid and process start) and for 120 s; only its own process removes it" || bad "a marker counts only while its asctl runs (its pid and process start) and for 120 s; only its own process removes it" "see above"
import os, subprocess, sys, time
sys.path.insert(0, sys.argv[1]); from asc import cli, registry
id4 = sys.argv[2]; me, start = os.getpid(), cli._proc_start(os.getpid())
put = lambda **k: registry.write_private(cli.mark_file(id4), dict({"word": "stopping", "pid": me, "start": start, "at": time.time()}, **k))
put(); assert cli.mark_of(id4) == "stopping", cli.mark_of(id4)
dead = subprocess.Popen(["true"]); dead.wait()
put(pid=dead.pid); assert cli.mark_of(id4) == "", "a marker of an ended asctl counted"
put(start="1"); assert cli.mark_of(id4) == "", "a marker of another process with its pid counted"
put(start=None); assert cli.mark_of(id4) == "", "a marker with no process start counted"
z = subprocess.Popen(["sleep", "0.1"]); zs = cli.live.proc_stat(z.pid)[2]; time.sleep(0.6)
put(pid=z.pid, start=zs); zm = cli.mark_of(id4); z.wait(); assert zm == "", "a marker of an asctl that ended, not yet reaped, counted"
put(at=time.time() - 121); assert cli.mark_of(id4) == "", "a marker past 120 s counted"
put(at=time.time() - 115); assert cli.mark_of(id4) == "stopping", "a marker under 120 s not counted"
put(at=time.time() + 60); assert cli.mark_of(id4) == "", "a marker from the future counted"
put(word="ended"); assert cli.mark_of(id4) == "", "another word counted"
put(pid=1); cli._unmark(id4); assert os.path.exists(cli.mark_file(id4)), "another process's marker removed"
os.unlink(cli.mark_file(id4))
PY
python3 -I - "$REPO" "$im" <<'PY' && ok "an action's marker: written once nothing can refuse it, the outer action's word inside another, gone when done or ended" || bad "an action's marker: written once nothing can refuse it, the outer action's word inside another, gone when done or ended" "see above"
import os, sys
sys.path.insert(0, sys.argv[1]); from asc import cli, registry
id4 = sys.argv[2]
with cli.action_mark(id4, "restarting"):
    assert cli.mark_of(id4) == "", "a marker before mark_now"
    with cli.action_mark(id4, "stopping"):
        cli.mark_now(id4)
    assert cli.mark_of(id4) == "restarting", cli.mark_of(id4)
    cli.mark_done(id4); assert cli.mark_of(id4) == "", "a marker after its claude came up"
    cli.mark_now(id4); assert cli.mark_of(id4) == "", "a marker written again once done"
assert not os.path.exists(cli.mark_file(id4))
try:
    with cli.action_mark(id4, "starting"):
        cli.mark_now(id4); assert cli.mark_of(id4) == "starting"
        raise RuntimeError("stop")
except RuntimeError:
    pass
assert not os.path.exists(cli.mark_file(id4)), "a marker left by an action that failed"
cli.mark_now(id4); assert not os.path.exists(cli.mark_file(id4)), "a marker written with no action"
with registry.entry_lock(id4):
    assert cli.mark_of(id4) == "", "a lock alone (rename, rc, the watcher) marked"
PY
python3 -I - "$REPO" "$im" <<'PY' && ok "a restart of claudes outside its tmux session and the watcher's restart: restarting" || bad "a restart of claudes outside its tmux session and the watcher's restart: restarting" "see above"
import sys
sys.path.insert(0, sys.argv[1]); from asc import cli, registry, watch
id4 = sys.argv[2]; e = registry.find(registry.load(), id4); seen = []
cli.copy_busy = lambda *a: ""
cli.end_outside = lambda e, s, *a: seen.append(cli.mark_of(id4)) or "ended"
cli._on = lambda *a, **k: 0
with cli.action_mark(id4, "restarting"):
    assert cli._restart_copies(e, [], [{"pid": 1, "pane": None}]) == 0
assert seen == ["restarting"], seen
def on(id4, *a, **k):
    cli.mark_now(id4); seen.append(cli.mark_of(id4)); k["starting"](); return 0
cli._on = on
watch.tmuxctl.panes = lambda *a, **k: [{"pane_id": "%1", "pane_pid": 1}]
assert watch._restart(e, (143, 0, "", 1), "proof", {"restarted": False}) == ""
assert seen == ["restarting", "restarting"], seen
PY
# trust: from Enter until its claude is up, starting (its screen no longer shows the prompt)
mkdir -p "$HOME/mkt"
asctl new "$HOME/mkt" --name mkt >/dev/null; it=$(jq -r --arg c "$HOME/mkt" '[.entries[] | select(.cwd == $c) | .id4] | last // empty' "$REG")
[ -n "$it" ] && [ "$(jqe ".entries[\"$it\"].awaiting_trust.mode")" = auto ] || stop "a favorite waiting at the trust prompt for marks"
printf '3\n' > "$HOME/fake-slow-start"
during "$it" asctl trust "$it"
rm -f "$HOME/fake-slow-start"
seen -x starting "$T/mk-states" && ! seen -x "waiting at a prompt" "$T/mk-states" && claude_now "mkt-$it" >/dev/null \
	&& ok "trust: starting from Enter until its claude is up, never waiting at a prompt" || bad "trust: starting from Enter until its claude is up, never waiting at a prompt" "trust: $(states) / $(cat "$T/mk-out")"
asctl off "$it" --force >/dev/null; asctl forget "$it" >/dev/null
# Last, the check that waits out claude.ai's 10 s: a start's title sent while it shows on.
asctl rc "$im" on >/dev/null; touch "$HOME/fake-title-silent"
during "$im" asctl on "$im"
rm -f "$HOME/fake-title-silent"
# on in 5 looks or more of the title's 10 s (one look takes about 0.3 s here), not only in the one after it ended
[ "$(grep -cx on "$T/mk-raw")" -ge 5 ] && seen -F "its claude.ai title not confirmed" "$T/mk-out" \
	&& ok "starting ends once its claude is up: on while the start still sends its claude.ai title" || bad "starting ends once its claude is up: on while the start still sends its claude.ai title" "on with title: $(states) / $(cat "$T/mk-out")"
asctl off "$im" --force >/dev/null; asctl forget "$im" >/dev/null; rm -f "$(tfile "$MK")"; rm -rf "${SD:?}/rc/$im"
}

run_cases asc no_tmux_server version main shared_stale guards on_gates new_session rc_now rc_menu_off rc_menu events rc_slow rc_slow_seen rc_slow_typed rc_left new_name restart_name outside outside_hold outside_bg restart_copies restart_ended watcher_memory watcher_follow watcher_ended watcher_reasons watcher_others boot boot_after asctl_setup trust_watch mcp_prompt mcp_trust trust_layouts off_survivor shell_start tmux_silent start_folder exit_off rc_title marks gone retention launcher logout

echo "asc: $pass passed, $fail failed"
[ "$fail" = 0 ]
