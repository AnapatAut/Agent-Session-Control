#!/usr/bin/env bash
# The dashboard server (asc/dash.py) over its unix socket, with curl, in a throwaway HOME, a
# tmux server of its own and the fake claude of tests/asc.sh.
#   tests/dash.sh                  about 2 min
#   ASC_ONLY=<case,...> tests/dash.sh   only those cases (tests/cases.sh)
# Its mutants (changes to the dashboard each check must catch) are in tests/mutants-dash.txt,
# run by tests/mutate.sh. TEST_STOP_AT=<check>: exit right after that check's FAIL.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d) || exit 2
export ASC_TMUX_SOCKET="asc-dash-$$" ASC_CLAUDE="$REPO/tests/asc/bin/claude"
export HOME="$T/home" XDG_STATE_HOME="" XDG_CONFIG_HOME="" XDG_RUNTIME_DIR="$T/run" SHELL=/bin/bash
unset TMUX
mkdir -p "$HOME" "$T/fakebash" "$T/run"
chmod 700 "$T/run"
cp "$(command -v bash)" "$T/fakebash/claude"
export FAKE_BASH="$T/fakebash/claude"
# Memory as asctl sees it (asc/memory.py): plenty, unless a test says otherwise.
# memory total and available, and swap total and free if given (else no swap), in kB
mem() { printf 'MemTotal: %s kB\nMemAvailable: %s kB\nSwapTotal: %s kB\nSwapFree: %s kB\n' "$1" "$2" "${3:-0}" "${4:-0}" > "$T/meminfo"; }
export ASC_MEMINFO="$T/meminfo"
export ASC_SYSTEMCTL="$REPO/tests/asc/bin/systemctl"  # never the real one (On with no server)
export ASC_LINGER_DIR="$T/linger"  # linger as the state says it: a folder of the run's, not the machine's
export ASC_CLAUDE_MANAGED="$T/managed"  # Claude Code's managed settings: a folder of the run's, not the machine's
mem 32000000 16000000
export PATH="$REPO/tests/dash/bin:$PATH"  # a fake tailscale (the operator setting) and ip (fixed addresses)
tm() { tmux -L "$ASC_TMUX_SOCKET" -f /dev/null "$@"; }
DPID=
. "$REPO/tests/reap.sh"
# What the run started ends before its folder goes (else a dashboard's action still running
# writes into it again after the rm), and before each case (fresh): its jobs and their children
# (the dashboard and its actions among them), then the test tmux server and what its panes run.
# Each call to that server has a time limit: kill-server once hung for hours on a stuck test
# server (and with it this run).
end_started() {
	local srv panes=
	reap $$
	srv=$(timeout -k 1 5 tmux -L "$ASC_TMUX_SOCKET" -f /dev/null display -p '#{pid}' 2>/dev/null) && tree_of "$srv" && panes=${kids[*]}
	timeout -k 2 10 tmux -L "$ASC_TMUX_SOCKET" -f /dev/null kill-server 2>/dev/null
	# shellcheck disable=SC2086  # pids
	end_pids $panes
}
cleanup() {
	end_started
	rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$ASC_TMUX_SOCKET"; rm -rf "$T"
}
trap cleanup EXIT
pass=0 fail=0
# One check, one fixed name: `ok NAME` or `bad NAME [DETAILS]`, the same NAME both ways, never a
# value in it, and run once: not in a loop or a function (tests/checklint.py, run by
# tests/lint.sh). DETAILS, what was seen, go on the lines after the FAIL, each indented.
# `skip NAME WHY` for a check that cannot run here.
ok()   { echo "  ok    $1"; pass=$((pass + 1)); }
bad()  { echo "  FAIL  $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; fail=$((fail + 1)); [ "${TEST_STOP_AT-}" != "$1" ] || exit 1; }
skip() { echo "  skip  $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; }
# A setup step that did not come (what the test itself started: a claude in a session it made, a
# process of its own): one FAIL, "setup: NAME" (NAME fixed, as a check's), and the suite ends there,
# as each check after it would test nothing. Its exit must end the suite: never inside ( ), $( ),
# <( ), a pipeline or an & job.
stop() { echo "  FAIL  setup: $1"; [ -z "${2-}" ] || printf '        %s\n' "${2//$'\n'/$'\n'        }"; fail=$((fail + 1)); echo "dash: $pass passed, $fail failed (stopped at a setup step)"; exit 1; }
# Waits: CMD... (run in this shell, so a function may set variables) every 0.1 s until it succeeds
# (poll) or fails (poll_gone), at most LIMIT whole seconds of pauses, then once more; non-zero at
# the limit. Each wait's status must be used: a check, `|| stop`, or `|| return 1` in a helper
# (tests/checklint.py).
poll()      { local _poll_i; for ((_poll_i = 0; _poll_i < $1 * 10; _poll_i++)); do "${@:2}" && return 0; sleep 0.1; done; "${@:2}"; }
poll_gone() { local _poll_i; for ((_poll_i = 0; _poll_i < $1 * 10; _poll_i++)); do "${@:2}" || return 0; sleep 0.1; done; ! "${@:2}"; }
asctl() { "$REPO/bin/asctl" "$@"; }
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
# Put together at run time, so the privacy check does not read them as real ones.
E=@ N=.ts
LOGIN="someone${E}example.com" HOST="machine.example${N}.net"
SOCK="$T/run/asctl/dash.sock"
CONF="$HOME/.config/agent-session-control/dash.json"
# curl to the dashboard as tailscale serve would pass it on: the login and host headers.
# The client address tailscale serve passes on: another machine (TEST-NET-1, RFC 5737).
XFF="X-Forwarded-For: 192.0.2.10"
# As tailscale serve passes a request to a unix socket: Host: localhost, the browser's host in
# X-Forwarded-Host.
XFH="X-Forwarded-Host: $HOST"
dc() { curl -s --unix-socket "$SOCK" -H "Tailscale-User-Login: $LOGIN" -H "Host: localhost" -H "$XFH" -H "$XFF" "$@"; }
code() { dc -o /dev/null -w '%{http_code}' "$@"; }
# The status of a GET sent as raw header lines (curl folds a doubled Host into one).
raw() {
	python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
s.sendall(("GET /api/state HTTP/1.1\r\n" + "".join(h + "\r\n" for h in sys.argv[2:]) + "Connection: close\r\n\r\n").encode())
print(s.recv(64).split()[1].decode())' "$SOCK" "$XFF" "$XFH" "$@"
}
# Send stdin as is on one connection; print the status code of every response until it closes.
rawsend() {
	python3 -I -c 'import re, socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(5); s.connect(sys.argv[1])
s.sendall(sys.stdin.buffer.read().replace(b"\n", b"\r\n"))
data = b""
try:
    while True:
        b = s.recv(65536)
        if not b:
            break
        data += b
except socket.timeout:
    data += b" TIMEOUT"
print(" ".join(m.decode() for m in re.findall(rb"HTTP/1\.[01] ([0-9]{3})", data)) + (" open" if data.endswith(b" TIMEOUT") else ""))' "$SOCK"
}
token() { dc "http://x$PREFIX/" | sed -n 's/.*name="asctl-token" content="\([^"]*\)".*/\1/p'; }
# The token goes to curl as a header file from printf (a builtin: in no process's arguments,
# which any user on the machine can read with ps); tests/checklint.py refuses it on a command line.
# POST an action; prints the HTTP code, then the body.
post() { dc -w '\n%{http_code}' -X POST -H "Origin: https://$HOST" -H @<(printf 'X-Asctl-Token: %s\n' "$TOK") \
	-H 'Content-Type: application/json' --data "$1" "http://x$PREFIX/api/action"; }
state() { dc "http://x$PREFIX/api/state"; }
# The arguments of the last claude started (a /rename typed after a start comes later in the log).
lastargs() { grep ' args=' "$HOME/claude-args.log" | tail -1; }
# Up once it answers, whatever the answer: with another user as the operator it refuses every
# request (403), the page's files too (000: nothing listens yet).
start_dash() {
	"$REPO/bin/asctl" dash --idle "${1:-0}" 2>"$T/dash.err" & DPID=$!
	local i; for i in $(seq 1 50); do [ "$(code "http://x$PREFIX/app.css")" != 000 ] && return 0; sleep 0.1; done; return 1
}
stop_dash() { kill "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=; }
claude_in() {
	local i pp
	for i in $(seq 1 50); do
		for pp in $(tm list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null); do
			local c=$pp
			[ "$(cat /proc/"$pp"/comm 2>/dev/null)" = claude ] || c=$(pgrep -P "$pp" -x claude | head -1)
			[ -n "$c" ] && [ -f "$HOME/.claude/sessions/$c.json" ] && { echo "$c"; return 0; }
		done
		sleep 0.2
	done
	return 1
}
W="$T/work"; mkdir -p "$W"
printf '%s\n' "$W" > "$HOME/fake-trusted"
# The folder Claude Code keeps the transcripts of a conversation started in folder $1 in (its
# name as asc/past.py project_name writes it; these paths are ASCII), made. Prints it.
pdir() { local d; d="$HOME/.claude/projects/$(printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$d" && printf '%s\n' "$d"; }
SID=11111111-2222-4333-8444-555555555555
PREFIX=
# A refusal is exit 1 at once; a server that starts anyway is cut off by timeout (124).
refuses() { timeout 5 "$REPO/bin/asctl" dash --idle 0 2>"$T/err"; [ $? = 1 ]; }
# No login: as an install check fetches the manifest, worker and icons, outside the page.
anon() { curl -s --unix-socket "$SOCK" -H "Host: localhost" "$@"; }
acode() { anon -o /dev/null -w '%{http_code}' "$@"; }
REG="$HOME/.local/state/agent-session-control/registry.json"
# Each case's setup: no checks (a case's own checks, the starts of its dashboard among them,
# stay in it). Every case but page starts with fresh, from what the preamble leaves, so that it
# tests the same run alone (ASC_ONLY) as after the cases before it: nothing the run started
# still running, no tmux server, a new HOME and runtime folder, plenty of memory, no prefix, no
# token.
fresh() {
	end_started
	DPID='' PREFIX='' TOK=''
	find "$T" -mindepth 1 -maxdepth 1 ! -name fakebash ! -name work -exec rm -rf {} +
	mkdir -p "$HOME" "$T/run"; chmod 700 "$T/run"
	printf '%s\n' "$W" > "$HOME/fake-trusted"
	mem 32000000 16000000
}
# The config and the socket folder as the config case leaves them, with the prefix $1 if given.
dash_conf() {
	mkdir -p "$(dirname "$CONF")" "$T/run/asctl"
	if [ -n "${1-}" ]; then
		printf '{"login": "%s", "host": "%s", "prefix": "%s"}\n' "$LOGIN" "$HOST" "$1" > "$CONF"
	else
		printf '{"login": "%s", "host": "%s"}\n' "$LOGIN" "$HOST" > "$CONF"
	fi
	chmod 755 "$(dirname "$CONF")" "$T/run"; chmod 644 "$CONF"; chmod 700 "$T/run/asctl"
	PREFIX=${1-}
}
tmux_up() { tm start-server \; set -g exit-empty off || stop "the tmux server for the case"; }
# fresh, configured, the tmux server and a dashboard up, its token in TOK.
dash_up() {
	fresh; dash_conf; tmux_up
	start_dash || stop "a dashboard for the case"
	TOK=$(token)
}
# A claude in tmux session dev, not a favorite; its pid in pid.
dev_up() {
	tm new-session -d -s dev -c "$W" -- "$ASC_CLAUDE" --session-id "$SID" --name dev
	pid=$(claude_in dev) || stop "a claude in dev for the case"
}
# The favorite trio, on (its claude in tmux session trio-ID); its id in id3.
trio_fav() {
	tm new-session -d -s trio -c "$W" -- "$ASC_CLAUDE" --session-id 44444444-5555-4666-8777-888888888888
	p3=$(claude_in trio) || stop "a claude in trio for the case"
	asctl fav "$p3" --name trio >/dev/null || stop "trio a favorite for the case"
	id3=$(jq -r '.entries[] | select(.name == "trio") | .id4' "$REG")
}
trio_off() { asctl off "$id3" --force >/dev/null || stop "trio off for the case"; }
# The page as a browser gets it, in $T/page.
page_get() { dc -f -o "$T/page" "http://x$PREFIX/" || stop "the page for the case"; }
# The maskable icon drawn and cached as the dashboard does it (with no dashboard: the case starts
# its own), its cache file in ic.
icon_cached() {
	ic=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import icons
icons.icon("icon-maskable-512.png"); print(icons.cache_path("icon-maskable-512.png"))' "$REPO") && [ -s "$ic" ] \
		|| stop "the icon cache for the case"
}

case_page() {
echo "== the page's own logic (tests/dash/page.js, in node)"
if command -v node >/dev/null; then
	# Its checks relayed as they come (their names are page.js's own, fixed there), a FAIL's details
	# (the indented lines after it) with it. Any other line, such as the stack trace of an app.js
	# that does not load, goes into one FAIL of its own.
	other='' pfails=0 last=''
	while IFS= read -r line; do
		case $line in
		"  ok    "*) ok "${line#  ok    }"; last= ;;
		"  FAIL  "*) bad "${line#  FAIL  }"; pfails=$((pfails + 1)); last=fail ;;
		"        "*) if [ "$last" = fail ]; then echo "$line"; else other+="$line"$'\n'; fi ;;
		*) other+="$line"$'\n'; last= ;;
		esac
	done < <(node "$REPO/tests/dash/page.js" "$REPO" 2>&1)
	wait $!; prc=$?
	[ -z "$other" ] && ok "page: nothing from node but its checks" || bad "page: nothing from node but its checks" "${other%$'\n'}"
	{ [ "$prc" = 0 ] && [ "$pfails" = 0 ]; } || { [ "$prc" = 1 ] && [ "$pfails" -gt 0 ]; } && ok "page: node's exit status matches its checks" \
		|| bad "page: node's exit status matches its checks" "exit $prc with $pfails FAIL lines"
else
	skip "page: the page's own logic" "node not installed"
fi
}

case_config() {
echo "== config"
fresh
refuses && ok "dash refuses to start without a config" || bad "dash refuses to start without a config" "dash started without a config"
seen 'login and host allowed' "$T/err" && ok "it says what the config needs" || bad "it says what the config needs" "no hint: $(cat "$T/err")"
mkdir -p "$(dirname "$CONF")"
printf '{"login": "%s"}\n' "$LOGIN" > "$CONF"
refuses && ok "dash refuses a config with no host" || bad "dash refuses a config with no host" "dash started with no host"
printf '{"login": "%s", "host": "%s"}\n' "$LOGIN" "$HOST" > "$CONF"
chmod 700 "$(dirname "$CONF")"; chmod 664 "$CONF"
refuses && seen 'chmod go-w' "$T/err" && ok "dash refuses a config others can write" || bad "dash refuses a config others can write" "dash used a config others can write: $(cat "$T/err")"
chmod 644 "$CONF"; chmod 775 "$(dirname "$CONF")"
refuses && ok "dash refuses a config in a folder others can write" || bad "dash refuses a config in a folder others can write" "dash used a config in a folder others can write"
chmod 755 "$(dirname "$CONF")"
mkdir -p "$T/open"; chmod 777 "$T/open"; mv "$CONF" "$T/open/dash.json"; ln -s "$T/open/dash.json" "$CONF"
refuses && ok "and a symlinked config in a folder others can write" || bad "and a symlinked config in a folder others can write" "dash used a symlinked config in an open folder"
rm "$CONF"; mv "$T/open/dash.json" "$CONF"
chmod 755 "$T/run"; mkdir -p "$T/run/asctl"; chmod 755 "$T/run/asctl"
refuses && ok "dash refuses a socket folder that is not 0700" || bad "dash refuses a socket folder that is not 0700" "dash used a socket folder others can open"
chmod 700 "$T/run/asctl"
}

case_socket() {
echo "== the socket and the checks on every request"
fresh; dash_conf; tmux_up
start_dash && [ "$(code http://x/app.css)" = 200 ] && ok "dash listens on its socket" || bad "dash listens on its socket" "no socket, or app.css not served: $(cat "$T/dash.err")"
[ "$(stat -c %a "$SOCK")" = 600 ] && ok "socket mode 0600" || bad "socket mode 0600" "socket mode $(stat -c %a "$SOCK")"
[ "$(stat -c %a "$T/run/asctl")" = 700 ] && ok "socket folder 0700" || bad "socket folder 0700" "socket folder $(stat -c %a "$T/run/asctl")"
[ "$(code http://x/api/state)" = 200 ] && ok "the right login and host: 200" || bad "the right login and host: 200" "the right login and host: $(code http://x/api/state)"
[ "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H "Host: $HOST" http://x/api/state)" = 403 ] && ok "no login header: 403" || bad "no login header: 403" "no login header let in"
r=$(curl -s -D - --unix-socket "$SOCK" -H "Host: $HOST" http://x/)
seen '^HTTP/1.[01] 403' <<<"$r" && seen -i '^content-type: text/html' <<<"$r" && seen -F '<title>machine · Agent Session Control</title>' <<<"$r" \
	&& seen 'href="favicon.svg?v=' <<<"$r" && ! seen -i 'asctl-token\|@TOKEN@\|<script' <<<"$r" \
	&& ok "the page refused: 403 with its title and tab icon only (no token, no script)" || bad "the page refused: 403 with its title and tab icon only (no token, no script)" "refused page: $r"
curl -s --unix-socket "$SOCK" -H "Host: $HOST" http://x/api/state | seen -x '{"error": "forbidden"}' && ok "the API refused: plain JSON 403" || bad "the API refused: plain JSON 403" "refused API body changed"
[ "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H "Tailscale-User-Login: other${E}example.com" -H "Host: $HOST" -H "$XFH" -H "$XFF" http://x/api/state)" = 403 ] && ok "another login: 403" || bad "another login: 403" "another login let in"
[ "$(raw "Host: $HOST" "Tailscale-User-Login: $LOGIN")" = 200 ] && ok "raw request with the right headers: 200" || bad "raw request with the right headers: 200" "raw request refused"
[ "$(raw "Host: $HOST" "Tailscale-User-Login: $LOGIN" "Tailscale-User-Login: $LOGIN")" = 403 ] && ok "the login header twice: 403" || bad "the login header twice: 403" "a doubled login header let in"
[ "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H "Tailscale-User-Login: $LOGIN" -H "Host: evil.example" -H "$XFH" -H "$XFF" http://x/api/state)" = 403 ] && ok "another Host (neither localhost nor the host): 403" || bad "another Host (neither localhost nor the host): 403" "another Host let in"
xfh() { curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H "Tailscale-User-Login: $LOGIN" -H "Host: localhost" -H "$XFF" "$@" http://x/api/state; }
[ "$(xfh)" = 403 ] && ok "no X-Forwarded-Host: 403" || bad "no X-Forwarded-Host: 403" "no X-Forwarded-Host let in"
[ "$(xfh -H 'X-Forwarded-Host: evil.example')" = 403 ] && ok "another X-Forwarded-Host: 403" || bad "another X-Forwarded-Host: 403" "another X-Forwarded-Host let in"
[ "$(xfh -H "$XFH" -H "$XFH")" = 403 ] && ok "X-Forwarded-Host twice: 403" || bad "X-Forwarded-Host twice: 403" "a doubled X-Forwarded-Host let in"
[ "$(raw "Host: $HOST" "Host: evil.example" "Tailscale-User-Login: $LOGIN")" = 403 ] && ok "two Host headers: 403" || bad "two Host headers: 403" "two Host headers let in"
second="GET /api/state HTTP/1.1
Host: $HOST
$XFF
$XFH
Tailscale-User-Login: $LOGIN
"
r=$(printf 'GET / HTTP/1.1\nHost: %s\n%s\n%s\nTailscale-User-Login: evil%sexample.com\nContent-Length: %s\n\n%s\n' "$HOST" "$XFF" "$XFH" "$E" "$(( ${#second} + $(printf '%s' "$second" | tr -cd '\n' | wc -c) + 2 ))" "$second" | rawsend)
[ "$r" = 403 ] && ok "a request smuggled in a refused one's body is never answered (one request per connection)" || bad "a request smuggled in a refused one's body is never answered (one request per connection)" "smuggling: responses $r"
r=$(printf 'GET /api/state HTTP/1.1\nHost: %s\n%s\n%s\nTailscale-User-Login: %s\n\nGET /api/state HTTP/1.1\nHost: %s\n%s\n%s\nTailscale-User-Login: %s\n\n' "$HOST" "$XFF" "$XFH" "$LOGIN" "$HOST" "$XFF" "$XFH" "$LOGIN" | rawsend)
[ "$r" = 200 ] && ok "keep-alive: the connection closes after one response" || bad "keep-alive: the connection closes after one response" "keep-alive: responses $r"
r=$(printf 'POST /api/action HTTP/1.1\nHost: %s\n%s\n%s\nTailscale-User-Login: %s\nTransfer-Encoding: chunked\n\n0\n\n' "$HOST" "$XFF" "$XFH" "$LOGIN" | rawsend)
[ "$r" = 400 ] && ok "a chunked body: 400" || bad "a chunked body: 400" "a chunked body: $r"
r=$(printf 'GET /api/state HTTP/1.1\nHost: %s\n%s\n%s\nTailscale-User-Login: %s\nContent-Length: 3\n\nabc' "$HOST" "$XFF" "$XFH" "$LOGIN" | rawsend)
[ "$r" = 400 ] && ok "a GET with a body: 400" || bad "a GET with a body: 400" "a GET with a body: $r"
refuses && ok "a second dash refuses the socket in use" || bad "a second dash refuses the socket in use" "a second dash took the socket"
[ "$(code http://x/app.css)" = 200 ] && ok "the first one still answers" || bad "the first one still answers" "the first dash lost its socket"
[ "$(code http://x/nope)" = 404 ] && ok "an unknown path: 404" || bad "an unknown path: 404" "an unknown path: $(code http://x/nope)"
hdr=$(dc -D - -o "$T/page" http://x/)
seen -i "^content-security-policy: default-src 'self'; script-src 'self'" <<<"$hdr" && ok "the page has a strict CSP" || bad "the page has a strict CSP" "no strict CSP"
seen -i '^x-frame-options: DENY' <<<"$hdr" && seen -i '^cache-control: no-store' <<<"$hdr" && ok "no framing, no caching" || bad "no framing, no caching" "framing or caching allowed"
seen -i '^connection: close' <<<"$hdr" && ok "responses say Connection: close" || bad "responses say Connection: close" "no Connection: close"
TOK=$(token)
[ ${#TOK} -ge 40 ] && ok "the page carries a token" || bad "the page carries a token" "no token in the page"
grep -E '<script>|<script [^>]*>[^<]' "$T/page" >/dev/null && bad "the page has no inline script" "the page has inline script" || ok "the page has no inline script"
[ "$(code http://x/app.js)" = 200 ] && [ "$(code http://x/app.css)" = 200 ] && ok "app.js and app.css served" || bad "app.js and app.css served" "static files missing"
# Reading outerHTML (to compare two rows) is fine; any way of turning a string into HTML is not.
grep -nE '(inner|outer)HTML[[:space:]]*\+?=|insertAdjacentHTML|document\.write|createContextualFragment|DOMParser|srcdoc' "$REPO/asc/web/app.js" "$REPO/asc/web/splash.js" >/dev/null && bad "app.js sets text only (no innerHTML)" "app.js writes HTML from strings" || ok "app.js sets text only (no innerHTML)"
grep -nE '\b(window\.)?(confirm|prompt|alert)\(' "$REPO/asc/web/app.js" >/dev/null && bad "app.js asks with its own dialog (no confirm, prompt or alert)" "app.js uses the browser's own dialogs" || ok "app.js asks with its own dialog (no confirm, prompt or alert)"
}

case_pwa() {
echo "== the installable app (PWA)"
dash_up; page_get
m=$(anon "http://x$PREFIX/manifest.json?v=1")
jq -e '.display == "standalone" and (.short_name | startswith("machine")) and .x_title == "machine · Agent Session Control" and (.start_url | startswith("./?v="))
	and .scope == "./" and (.id | test("v=")) and (.icons | length == 4)' <<<"$m" >/dev/null \
	&& ok "the manifest, without a login: standalone, relative URLs, versioned id" || bad "the manifest, without a login: standalone, relative URLs, versioned id" "manifest: $m"
anon -D - -o /dev/null "http://x/manifest.json" | seen -i '^content-type: application/manifest+json' && ok "the manifest's type" || bad "the manifest's type" "manifest type wrong"
miss=; for u in $(jq -r '.icons[].src' <<<"$m"); do [ "$(acode "http://x/$u")" = 200 ] || miss="$miss $u: $(acode "http://x/$u")"; done
[ -z "$miss" ] && ok "every icon the manifest names is served" || bad "every icon the manifest names is served" "not served:$miss"
sw=$(anon http://x/sw.js)
seen -F 'fetch(e.request)' <<<"$sw" && ! seen caches <<<"$sw" && ok "the worker passes through and never caches" || bad "the worker passes through and never caches" "worker: $sw"
miss=; for f in favicon-512.png apple-touch-icon.png splash-512.png icon-192.png icon-512.png icon-maskable-192.png icon-maskable-512.png; do
	h=$(anon -D - -o "$T/icon" "http://x/$f?v=1")
	seen -i '^content-type: image/png' <<<"$h" && seen -i '^cache-control: public' <<<"$h" \
		&& [ "$(head -c 4 "$T/icon" | od -An -tx1 | tr -d ' ')" = 89504e47 ] || miss="$miss $f"
done
[ -z "$miss" ] && ok "every icon is a PNG, served without a login, cacheable" || bad "every icon is a PNG, served without a login, cacheable" "not so:$miss"
# Pixels where the recipe needs them (asc/icons.py): maskable tile edge to edge with white only in
# its corners, the lime knob, a transparent favicon corner, the "any" icons plain white.
px() { anon "http://x/$1" | python3 -I -c 'import struct, sys, zlib
d = sys.stdin.buffer.read(); w, h, _, ct = struct.unpack(">IIBB", d[16:26]); n = 4 if ct == 6 else 3
i = 8; raw = b""
while i < len(d):
    ln, t = struct.unpack(">I4s", d[i:i + 8]); raw += d[i + 8:i + 8 + ln] if t == b"IDAT" else b""; i += 12 + ln
raw = zlib.decompress(raw); x, y = (int(v) for v in sys.argv[1:3]); o = y * (w * n + 1) + 1 + x * n
print(raw[o:o + n].hex())' "$2" "$3"; }
[ "$(px icon-maskable-512.png 0 0)" = ffffff ] && [ "$(px icon-maskable-512.png 256 0)" = 3d3df5 ] \
	&& [ "$(px icon-maskable-512.png 0 256)" = 3d3df5 ] && [ "$(px icon-maskable-512.png 336 256)" = d7f34f ] \
	&& ok "maskable icon: white corners, blue edges, the lime knob" || bad "maskable icon: white corners, blue edges, the lime knob" "maskable icon pixels: $(px icon-maskable-512.png 0 0) $(px icon-maskable-512.png 256 0) $(px icon-maskable-512.png 336 256)"
v=$(px icon-maskable-512.png 26 27)  # on the corner's curve: a blend, so edges are smooth
[ "$v" != ffffff ] && [ "$v" != 3d3df5 ] && ok "anti-aliased edges" || bad "anti-aliased edges" "hard edges: $v"
[ "$(px apple-touch-icon.png 0 0)" = 3d3df5 ] && ok "apple-touch icon: full bleed" || bad "apple-touch icon: full bleed" "apple-touch corner: $(px apple-touch-icon.png 0 0)"
[ "$(px favicon-512.png 0 0)" = 00000000 ] && [ "$(px favicon-512.png 256 4)" = 3d3df5ff ] && ok "favicon: transparent corners" || bad "favicon: transparent corners" "favicon pixels"
[ "$(px icon-192.png 96 96)" = ffffff ] && [ "$(px icon-512.png 256 256)" = ffffff ] && ok "the any icons are plain white" || bad "the any icons are plain white" "any icons not white"
# Drawn once, then served from the cache (the server starts again after every idle exit).
# shellcheck disable=SC2012  # one cache file name, made by asctl
ic=$(ls "$HOME/.cache/agent-session-control/icons/"*-icon-maskable-512.png 2>/dev/null | head -1)
[ -n "$ic" ] && [ "$(stat -c %a "$(dirname "$ic")")" = 700 ] && [ "$(stat -c %a "$ic")" = 600 ] && cmp -s "$ic" <(anon http://x/icon-maskable-512.png) \
	&& ok "icons cached 0600 in a 0700 folder, the same bytes served" || bad "icons cached 0600 in a 0700 folder, the same bytes served" "no icon cache: $ic"
anon -D - -o /dev/null http://x/favicon.svg | seen -i '^content-type: image/svg+xml' && ok "favicon.svg" || bad "favicon.svg" "no favicon.svg"
[ "$(acode -I http://x/sw.js)" = 200 ] && ok "HEAD on a public file" || bad "HEAD on a public file"
r=""; for u in / /app.js /app.css /splash.js /api/state "/api/past?q=" /index.html /sw.js/ /./sw.js /%2e%2e/asc/dash.py /icon-1.png /favicon.ico; do
	[ "$(acode --path-as-is "http://x$u")" = 403 ] || r="$r $u"
done
[ -z "$r" ] && ok "everything else still needs the login (exact paths only)" || bad "everything else still needs the login (exact paths only)" "served without a login:$r"
r=$(printf 'GET /sw.js HTTP/1.1\nHost: localhost\nContent-Length: 3\n\nabc' | rawsend)
[ "$r" = 403 ] && ok "a public path with a body goes through the checks: 403" || bad "a public path with a body goes through the checks: 403" "a public path with a body: $r"
r=$(printf 'GET /sw.js HTTP/1.1\nHost: localhost\nTransfer-Encoding: chunked\n\n0\n\n' | rawsend)
[ "$r" = 403 ] && ok "a public path, chunked: 403" || bad "a public path, chunked: 403" "a public path, chunked: $r"
seen -F 'href="manifest.json?v=' "$T/page" && seen -F 'src="splash-512.png?v=' "$T/page" && ! seen -F '@V@' "$T/page" \
	&& ok "the page links the manifest and icons, versioned" || bad "the page links the manifest and icons, versioned" "page: no manifest link or @V@ left"
# Width, height or top animate on the main thread (a busy page makes them stutter); transform
# and opacity run on the compositor.
seen -E 'transition: transform' "$REPO/asc/web/app.css" && ! seen -E 'transition:[^;]*\b(width|height|top|left)\b' "$REPO/asc/web/app.css" \
	&& ok "the splash animates only transform and opacity" || bad "the splash animates only transform and opacity" "the splash animates a property the compositor cannot"
seen -F 'rel="preload" href="splash.js"' "$T/page" && seen -F 'rel="preload" href="splash-512.png?v=' "$T/page" \
	&& ok "the splash script and image are preloaded" || bad "the splash script and image are preloaded" "splash not preloaded"
seen -F 'serviceWorker.register("sw.js")' "$REPO/asc/web/app.js" && ok "the page registers the worker (relative, works under a prefix)" || bad "the page registers the worker (relative, works under a prefix)" "no worker registration"
seen -F '<h1>Agent Session Control</h1>' "$T/page" && ! seen -F '@TITLE@' "$T/page" && ! seen -F '@LABEL@' "$T/page" \
	&& ok "the page: the heading the app's own, the name and label filled in (the names: case name)" \
	|| bad "the page: the heading the app's own, the name and label filled in (the names: case name)" "page: $(grep -E '<title>|<h1>|apple-mobile-web-app-title' "$T/page")"
seen -F '$("host").textContent = hostLine(s, location.hostname);' "$REPO/asc/web/app.js" \
	&& ok "the line under the heading drawn by hostLine (the account @ the host: page.js)" \
	|| bad "the line under the heading drawn by hostLine (the account @ the host: page.js)" "app.js: $(grep -F '$("host")' "$REPO/asc/web/app.js")"
CSS="$REPO/asc/web/app.css"
seen -F '.mem { display: grid; grid-template-columns: minmax(7em, max-content) minmax(0, 1fr);' "$CSS" \
	&& seen -F 'grid-template-areas: "lab lab" "big bar" "foot foot";' "$CSS" \
	&& seen -F '  .mem { grid-template-columns: minmax(0, 1fr); grid-template-areas: "lab" "big" "bar" "key" "swap"; }' "$CSS" \
	&& seen -F '  .mem .foot { display: contents; }' "$CSS" \
	&& ok "the memory card: the bar's ends fixed (the figure's column as wide as 100% used); under it the swap pill and the key; a phone: the key, then the pill" \
	|| bad "the memory card: the bar's ends fixed (the figure's column as wide as 100% used); under it the swap pill and the key; a phone: the key, then the pill" "app.css: $(grep -E 'grid-template|\.mem \.foot' "$CSS")"
seen -F '.mem .key { position: relative; margin: -3px -8px -3px auto; padding: 3px 8px;' "$CSS" && seen -F '  .mem .key { grid-area: key; justify-self: start; margin: -3px -8px; }' "$CSS" \
	&& seen -F '.mem .key::before { content: ""; position: absolute; inset: -7px 0; }' "$CSS" \
	&& seen -F '.mem .key.short .end { display: none; }' "$CSS" && seen -F '.mem .key > :not(.chev)::before' "$CSS" \
	&& seen -F '.mem .key[aria-expanded="true"] .chev::after { content: "\25B4"; }' "$CSS" \
	&& ok "the key: one button the line long, a small highlight, 36px tall to a finger, its text where it was; a wrapped key drops the end of System; a swatch on each part, not the arrow" \
	|| bad "the key: one button the line long, a small highlight, 36px tall to a finger, its text where it was; a wrapped key drops the end of System; a swatch on each part, not the arrow" "app.css: $(grep -F '.mem .key' "$CSS")"
seen -F '.mem { position: relative; }' "$CSS" && seen -F '.mem .pop { position: absolute; z-index: 5;' "$CSS" \
	&& seen -F '.mem .pop .proc > span:first-child { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }' "$CSS" \
	&& seen -F '.mem .pop .proc > span:last-child { flex: none; white-space: nowrap; }' "$CSS" \
	&& ok "the pop-overs float over the page, placed from the card; a name too wide cut with an ellipsis, a size never wrapped" || bad "the pop-overs float over the page, placed from the card; a name too wide cut with an ellipsis, a size never wrapped" "app.css: $(grep -F '.pop' "$CSS")"
seen -F '.mem .lab { grid-area: lab; margin: 0; font-size: 13px; font-weight: 700;' "$CSS" && seen -F '.mem .det { margin-left: 8px; font-size: 12px; font-weight: 400;' "$CSS" \
	&& ok "the label MEMORY in 13px bold, used/total beside it in 12px regular" || bad "the label MEMORY in 13px bold, used/total beside it in 12px regular" "app.css: $(grep -E '\.mem \.(lab|det) ' "$CSS")"
seen -F '.mem.high .k-you { --seg: #a3171c; } .mem.high .k-users { --seg: var(--red); } .mem.high .k-sys { --seg: #f2a3a6; }' "$CSS" \
	&& ok "high memory: the bar's and the key's three shades red, darkest to lightest" || bad "high memory: the bar's and the key's three shades red, darkest to lightest" "app.css: $(grep -F '.mem.high' "$CSS")"
JS="$REPO/asc/web/app.js"
seen -F '$("mem-about").addEventListener("click", () => toggleMemPop("note"));' "$JS" && seen -F '$("mem-key").addEventListener("click", () => toggleMemPop("top"));' "$JS" \
	&& seen -F 'window.addEventListener("resize", () => { fitKey(); placePops(); });' "$JS" \
	&& seen -F 'document.addEventListener("click", memPopClick);' "$JS" && seen -F 'document.addEventListener("keydown", memPopKey);' "$JS" \
	&& ok "the i and the key open their pop-overs; a click elsewhere and Esc reach them; a resize fits the key and places them again" \
	|| bad "the i and the key open their pop-overs; a click elsewhere and Esc reach them; a resize fits the key and places them again" "app.js: $(grep -E 'addEventListener\((\"resize\"|\"click\", (\(\) => toggleMemPop|memPop)|\"keydown\", memPop)' "$JS")"
seen -F '.k-you { --seg: var(--dark); } .k-users { --seg: var(--mute); } .k-sys { --seg: var(--faint); }' "$REPO/asc/web/app.css" \
	&& ok "the bar and its key: you dark, other users grey, the system light" || bad "the bar and its key: you dark, other users grey, the system light" "app.css: $(grep -F -- '--seg' "$REPO/asc/web/app.css")"
seen -F '.mem.high .big { color: var(--red); }' "$REPO/asc/web/app.css" && ! seen -F '.mem.high .bar' "$REPO/asc/web/app.css" \
	&& ! seen -F '.mem.warn' "$REPO/asc/web/app.css" \
	&& ok "high memory: the card stays white; its figure turns red (the bar keeps its shades)" || bad "high memory: the card stays white; its figure turns red (the bar keeps its shades)" "app.css: $(grep -F '.mem.' "$REPO/asc/web/app.css" | grep -E 'warn|high')"
seen -F '[["all", "All"], ["on", "On"], ["off", "Off"]].map' "$REPO/asc/web/app.js" && ! seen -F '"Busy"]' "$REPO/asc/web/app.js" \
	&& ok "the chips: All, On, Off (no Busy: the rows show who works)" || bad "the chips: All, On, Off (no Busy: the rows show who works)" "app.js: $(grep -F '["all", "All"]' "$REPO/asc/web/app.js")"
! seen -F 'Memory is over' "$REPO/asc/web/app.js" && ok "high memory has no note above the card (the card turns red; nothing shifts)" \
	|| bad "high memory has no note above the card (the card turns red; nothing shifts)" "app.js puts a memory note in the banner"
seen -F '<div class="newrow"><div class="chips" id="chips" role="group" aria-label="Show"></div><button class="btn sm p" id="newbtn" type="button" aria-label="New session" title="New session">+ New<span class="lbl"> session</span></button></div>' "$T/page" \
	&& ok "the chips and New session share one row (chips first); its name New session, also as + New" || bad "the chips and New session share one row (chips first); its name New session, also as + New" "page: $(grep -F 'newbtn' "$T/page")"
seen -F 'padding: 9px 14px; min-height: 38px;' "$REPO/asc/web/app.css" && seen -F '.newrow .btn { margin: 0 0 0 auto; min-height: 38px; }' "$REPO/asc/web/app.css" \
	&& ok "New session is as tall as the chips (38px)" || bad "New session is as tall as the chips (38px)" "app.css: $(grep -E '^\.chip \{|min-height: 38px|\.newrow \.btn' "$REPO/asc/web/app.css")"
seen -F '@media (max-width: 480px) {' "$REPO/asc/web/app.css" && seen -F '  .newrow .btn .lbl { display: none; }' "$REPO/asc/web/app.css" \
	&& ok "a phone: New session reads + New (the chips fit beside it)" || bad "a phone: New session reads + New (the chips fit beside it)" "app.css: $(grep -F '.newrow' "$REPO/asc/web/app.css")"
seen -F '<div class="lab">MEMORY<span class="det" id="mem-det"></span><button class="about" id="mem-about" type="button" aria-expanded="false" aria-controls="mem-note" aria-label="About these memory numbers"><svg viewBox="0 0 16 16" aria-hidden="true">' "$T/page" \
	&& seen -F '<div class="pop note" id="mem-note" role="dialog" aria-label="About these memory numbers" hidden>Memory numbers may not be exact. Sessions start only below the orange mark.</div>' "$T/page" \
	&& ok "the memory card: used/total and the i by its label; the i's note a pop-over, hidden until asked (numbers not exact; the orange mark, no figure)" \
	|| bad "the memory card: used/total and the i by its label; the i's note a pop-over, hidden until asked (numbers not exact; the orange mark, no figure)" "page: $(grep -E 'mem-det|mem-note' "$T/page")"
seen -F '<div class="foot"><button class="swap" id="swap" type="button" aria-haspopup="dialog" aria-expanded="false" aria-controls="mem-swap" hidden disabled></button><button class="key" id="mem-key" type="button" aria-haspopup="dialog" aria-expanded="false" aria-controls="mem-top" hidden></button></div>' "$T/page" \
	&& seen -F '<div class="pop" id="mem-top" role="dialog" aria-label="Your biggest in RAM" hidden><div class="sub">Your biggest in RAM</div><div id="top"></div></div>' "$T/page" \
	&& seen -F '<div class="pop" id="mem-swap" role="dialog" aria-label="Swap by whom" hidden><div class="sub">Swap by whom</div><div id="swap-who"></div><div class="sub sep">Your biggest in swap</div><div id="swap-top"></div></div>' "$T/page" \
	&& seen -F '$("swap").addEventListener("click", () => toggleMemPop("swap"));' "$REPO/asc/web/app.js" \
	&& ok "the memory card has the swap pill (a button, off until it has swap by whom) and the key (a button opening your biggest in RAM) under its bar, all hidden until the state is drawn; swap by whom a pop-over of its own" \
	|| bad "the memory card has the swap pill (a button, off until it has swap by whom) and the key (a button opening your biggest in RAM) under its bar, all hidden until the state is drawn; swap by whom a pop-over of its own" "page: $(grep -E 'mem-key|mem-top|mem-swap' "$T/page") / $(grep -F 'toggleMemPop("swap")' "$REPO/asc/web/app.js")"
! seen -F '<summary>Your biggest processes</summary>' "$T/page" && ! seen -E 'id="mem"[^>]* title=' "$T/page" && ! seen -F 'title="Used' "$T/page" \
	&& ok "no tooltip on the memory card (the i says it), no biggest-processes section at the bottom (the key opens it)" \
	|| bad "no tooltip on the memory card (the i says it), no biggest-processes section at the bottom (the key opens it)" "page: $(grep -E 'biggest|title="Used' "$T/page")"
seen -F '<path d="M13.5 2.5v3h-3"/></svg></button><button class="rf gear" id="gear" type="button" aria-label="Settings" aria-haspopup="dialog" title="Settings"><svg width="15" height="15"' "$T/page" \
	&& seen -F '$("gear").addEventListener("click", () => openSheet("settings", "settings"));' "$JS" \
	&& seen -F '.upd .rf { position: relative; margin-right: 0; } .upd .rf::before { content: ""; position: absolute; inset: -6px; }' "$CSS" \
	&& seen -F '.upd .gear { margin: -4px -5px -4px 12px; }' "$CSS" \
	&& ! seen -F '<summary>Settings</summary>' "$T/page" && ! seen -F 'id="opts"' "$T/page" \
	&& ok "the gear after Refresh opens Settings (a sheet); 16px apart, each pressed 6px past its edges (4px between the two); no Settings section at the bottom" \
	|| bad "the gear after Refresh opens Settings (a sheet); 16px apart, each pressed 6px past its edges (4px between the two); no Settings section at the bottom" "page: $(grep -E 'gear|Settings' "$T/page") / $(grep -F '"gear"' "$JS")"
BACK='<a class="back" id="back" href="#" hidden><svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true"><path d="M11 3.5 5.5 9l5.5 5.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>Back</a>'
[ "$(grep -A1 -xF "$BACK" "$T/page" | tail -1)" = "<header>" ] && seen -xF 'backLink();' "$JS" \
	&& seen -F '.back { display: inline-flex; align-items: center; gap: 2px; margin: 0 0 6px -6px; padding: 6px 12px 6px 4px; border-radius: 999px;' "$CSS" \
	&& seen -F '.back:focus-visible { outline: 2px solid var(--blue); outline-offset: 0; }' "$CSS" \
	&& ok "Back: a link hidden until the page shows it, on its own line just above the header; backLink runs at the start" \
	|| bad "Back: a link hidden until the page shows it, on its own line just above the header; backLink runs at the start" "page: $(grep -A1 -F 'class="back"' "$T/page") / $(grep -F 'backLink' "$JS")"
seen -F '.lim .tks::before { content: ""; position: absolute; left: -11px; right: -11px; top: 12px; height: 4px; border-radius: 9px; background: #dcdce3; }' "$CSS" \
	&& seen -F '.lim input::-webkit-slider-runnable-track { height: 4px; border-radius: 9px; background: transparent; }' "$CSS" \
	&& seen -F '.lim input::-moz-range-track { height: 4px; border-radius: 9px; background: transparent; }' "$CSS" \
	&& seen -F '.lim .tks { position: absolute; left: 11px; right: 11px; top: 0; bottom: 0; pointer-events: none; }' "$CSS" \
	&& seen -F '.lim input:focus-visible { outline: none; }' "$CSS" && seen -F '.lim input:focus-visible::-webkit-slider-thumb { box-shadow: 0 1px 3px rgba(0,0,0,.3), 0 0 0 2px #fff, 0 0 0 4px var(--blue); }' "$CSS" \
	&& ok "the start limit's slider: its own track under the ticks, the input's clear, the ticks inset by half the thumb (at each stop's centre); the keyboard's ring on the thumb" \
	|| bad "the start limit's slider: its own track under the ticks, the input's clear, the ticks inset by half the thumb (at each stop's centre); the keyboard's ring on the thumb" "app.css: $(grep -F '.lim ' "$CSS")"
# A sheet's ✕ sits in the top right corner of its padding: the name and the folder line under it
# keep its width and a gap clear (a long folder ran into it).
xw=$(sed -n 's/^\.sheet \.x {.* right: 22px; width: \([0-9]*\)px;.*/\1/p' "$CSS")
h2=$(sed -n 's/^\.sheet h2 {.* padding-right: \([0-9]*\)px;.*/\1/p' "$CSS"); s2=$(sed -n 's/^\.sheet \.s2 {.* padding-right: \([0-9]*\)px;.*/\1/p' "$CSS")
seen -F '.sheet { position: relative;' "$CSS" && seen -F 'padding: 22px 22px max(22px, env(safe-area-inset-bottom));' "$CSS" \
	&& [ -n "$xw" ] && [ "${h2:-0}" -ge $((xw + 8)) ] && [ "${s2:-0}" -ge $((xw + 8)) ] \
	&& ok "a sheet's name and its folder line keep clear of the ✕ (its width and a gap)" \
	|| bad "a sheet's name and its folder line keep clear of the ✕ (its width and a gap)" "app.css: $(grep -E '^\.sheet( \.x| h2| \.s2)? ' "$CSS")"
seen -F '.tag.beat { padding: 2px 7px; }' "$CSS" && seen -F '.tag { display: inline-flex; align-items: center; font-size: 11px; font-weight: 700; padding: 3px 8px;' "$CSS" \
	&& seen -F '.tag.beat svg { display: block; width: 14px; height: 14px; }' "$CSS" \
	&& seen -F '.tag.beat svg, .opt .t.ico svg { fill: none; stroke: currentColor; stroke-width: 2.4; stroke-linecap: round; stroke-linejoin: round; }' "$CSS" \
	&& seen -F '.opt .t.ico { display: flex; align-items: center; gap: 6px; } .opt .t.ico svg { flex: none; width: 16px; height: 16px; }' "$CSS" \
	&& ok "the heartbeat: a line in the text's colour (not filled), 14px in a row's tag 18px tall as the others, 16px before Resurrect's title on its line" \
	|| bad "the heartbeat: a line in the text's colour (not filled), 14px in a row's tag 18px tall as the others, 16px before Resurrect's title on its line" "app.css: $(grep -E '\.(tag(\.beat)?|t\.ico) ' "$CSS")"
# A class a row's tag carries must not be styled by another rule too: the heartbeat's was "res", which
# an action's result text also has, and took its margin (5px low beside the other tags). A rule that
# also needs a class no tag has (.st.wait, a status) does not reach a tag.
python3 -I -c 'import re, sys
css = re.sub(r"/\*.*?\*/", "", open(sys.argv[1]).read(), flags=re.S)
bad = []
for block in re.findall(r"([^{}]+)\{", css):
    for sel in block.split(","):
        for comp in re.split(r"[\s>+~]+", sel.strip()):
            cl = re.findall(r"\.([\w-]+)", comp)
            # a part that a tag matches (all its classes a tag can carry) but not as .tag
            if cl and set(cl) <= {"tag", "rc", "live", "down", "set", "wait", "beat"} and "tag" not in cl:
                bad.append(sel.strip())
assert not bad, bad' "$CSS" 2>"$T/err" \
	&& ok "a row's tag classes (rc, live, down, set, wait, beat): no rule but the tag's own (an action's result is .res)" || bad "a row's tag classes (rc, live, down, set, wait, beat): no rule but the tag's own (an action's result is .res)" "$(tail -3 "$T/err")"
# A row: its name and folder, then its tags in the rest of the row (no empty note column beside them);
# a phone: its tags under its name, indented as its name.
seen -F '       grid-template-columns: minmax(0, 1.5fr) minmax(0, 2.2fr) 24px; grid-template-areas: "head meta sw";' "$CSS" \
	&& seen -F '  .row { grid-template-columns: minmax(0, 1fr) 24px; grid-template-areas: "head sw" "meta meta";' "$CSS" \
	&& seen -xF '  .meta { padding-left: 20px; }' "$CSS" && ! seen -E '(^|[ ,])\.note\b|"note' "$CSS" \
	&& ok "a row: its name and folder, its tags in the rest of the row (no note column); a phone: its tags under its name" \
	|| bad "a row: its name and folder, its tags in the rest of the row (no note column); a phone: its tags under its name" "app.css: $(grep -nE 'grid-template-areas: "head|\.meta|\.note' "$CSS")"
# The swap pill: a button that looks as the pill did (off too: no greying); it wraps on a narrow card
# (not nowrap, no wider than the card); its arrow while it has a pop-over, a ring while open; a line
# in its pop-over between by whom and your biggest.
SW=$(sed -n '/^\.mem \.swap { /,/}/p' "$CSS")  # the whole rule
seen -F 'border: 0; font: inherit; font-size: 11px; font-weight: 700;' <<<"$SW" && seen -F 'max-width: 100%;' <<<"$SW" && ! seen -F 'nowrap' <<<"$SW" \
	&& seen -F 'background: var(--line); color: var(--mute); cursor: pointer; }' <<<"$SW" \
	&& seen -F '.mem .swap:disabled { opacity: 1; cursor: default; }' "$CSS" && seen -F '.mem .swap:not(:disabled)::before { content: ""; position: absolute; inset: -8px -4px; }' "$CSS" \
	&& seen -F '.mem .swap .chev::after { content: "\25BE"; margin-left: 4px; }' "$CSS" && seen -F '.mem .swap[aria-expanded="true"] .chev::after { content: "\25B4"; }' "$CSS" \
	&& seen -F '.mem .swap[aria-expanded="true"] { box-shadow: inset 0 0 0 1.5px currentColor; }' "$CSS" \
	&& seen -F '.mem .swap:focus-visible { outline: 2px solid var(--blue); outline-offset: 2px; }' "$CSS" \
	&& seen -F '.mem .pop .sub.sep { margin-top: 6px; padding-top: 8px; border-top: 1px solid var(--line); }' "$CSS" \
	&& ok "the swap pill: a button looking as the pill did (plain: no greying), wrapping on a narrow card, its arrow and a ring while open, a finger's tap target; a line between by whom and your biggest" \
	|| bad "the swap pill: a button looking as the pill did (plain: no greying), wrapping on a narrow card, its arrow and a ring while open, a finger's tap target; a line between by whom and your biggest" "app.css: $(grep -F '.mem .swap' "$CSS")"
}

# The config with show_user $1, a JSON value as written (dash_conf's modes), and $2 after it (more
# members, e.g. an old "name").
user_conf() { printf '{"login": "%s", "host": "%s", "show_user": %s%s}\n' "$LOGIN" "$HOST" "$1" "${2-}" > "$CONF"; }
# The names a client sees, as "<manifest short_name>|<x_title>|<title>|<h1>|<iOS title>|<403 title>"
# (the page as page_get left it in $T/page, the 403 page from a request with no login).
names_seen() {
	local m r
	m=$(anon "http://x/manifest.json")
	r=$(curl -s --unix-socket "$SOCK" -H "Host: $HOST" http://x/)
	printf '%s|%s|%s|%s|%s|%s\n' "$(jq -r .short_name <<<"$m")" "$(jq -r .x_title <<<"$m")" \
		"$(sed -n 's/.*<title>\(.*\)<\/title>.*/\1/p' "$T/page")" "$(sed -n 's/.*<h1>\(.*\)<\/h1>.*/\1/p' "$T/page")" \
		"$(sed -n 's/.*<meta name="apple-mobile-web-app-title" content="\([^"]*\)">.*/\1/p' "$T/page")" \
		"$(sed -n 's/.*<title>\(.*\)<\/title>.*/\1/p' <<<"$r")"
}

case_name() {
echo "== the app's name (the machine first; show_user)"
fresh; dash_conf; tmux_up
ME=$(id -un) TH=$' '
APP="Agent Session Control"
why=
for v in '"true"' '1' 'null' '[true]' '"yes"'; do
	user_conf "$v"
	refuses && seen 'show_user must be true or false' "$T/err" || why="$why $v: $(tail -1 "$T/err")"
	# a mutant run stops at a check: the first value taken already fails it (else all are told)
	[ -z "$why" ] || [ -z "${TEST_STOP_AT-}" ] || break
done
[ -z "$why" ] && ok "show_user not true or false stops the dashboard, saying why" \
	|| bad "show_user not true or false stops the dashboard, saying why" "taken or another error:$why"
dash_conf
start_dash || stop "a dashboard without show_user for the case"
page_get; got=$(names_seen)
[ "$got" = "machine$TH·${TH}$APP|machine · $APP|machine · $APP|$APP|machine$TH·${TH}$APP|machine · $APP" ] \
	&& ok "the name: the machine first (the tab, x_title, the 403 page), the heading the app's, the home screen's label with thin spaces" \
	|| bad "the name: the machine first (the tab, x_title, the 403 page), the heading the app's, the home screen's label with thin spaces" "seen: $got"
s=$(state)
jq -e --arg me "$ME" '.account == $me and .old_name == false' <<<"$s" >/dev/null \
	&& ok "state: the account (for the line under the heading), no old name" || bad "state: the account (for the line under the heading), no old name" "state: $(jq -c '{account, old_name}' <<<"$s")"
stop_dash
user_conf true
start_dash || stop "a dashboard with show_user for the case"
page_get; got=$(names_seen)
[ "$got" = "machine$TH·$TH$ME|$ME@machine · $APP|$ME@machine · $APP|$APP|machine$TH·$TH$ME|$ME@machine · $APP" ] \
	&& ok "show_user: the account@machine in the name, the home screen's label the machine then the account" \
	|| bad "show_user: the account@machine in the name, the home screen's label the machine then the account" "seen: $got"
stop_dash
user_conf false ', "name": "Old Name"'
start_dash || stop "a dashboard with an old name for the case"
page_get; got=$(names_seen) s=$(state)
[ "$got" = "machine$TH·${TH}$APP|machine · $APP|machine · $APP|$APP|machine$TH·${TH}$APP|machine · $APP" ] \
	&& jq -e '.old_name == true' <<<"$s" >/dev/null && seen -F "dash.json's \"name\" is no longer used" "$T/dash.err" \
	&& ok "an old name: taken without refusing, ignored (show_user false: the machine only), said in the log and the state" \
	|| bad "an old name: taken without refusing, ignored (show_user false: the machine only), said in the log and the state" "seen: $got; old_name: $(jq .old_name <<<"$s"); log: $(cat "$T/dash.err")"
stop_dash
user_conf false ', "name": 123'
start_dash && ok "an old name that 1.7.0 would refuse: taken all the same" || bad "an old name that 1.7.0 would refuse: taken all the same" "refused: $(cat "$T/dash.err")"
stop_dash
# The parts: the machine from host, the account, the names put together, all escaped.
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import dash
m = dash.machine
for h, w in [("box-1.example.net", "box-1"), ("box-1.example.net:8585", "box-1"), ("BOX.example.net", "box"),
             ("localhost", "localhost"), ("localhost:8585", "localhost"), ("192.0.2.1", ""), ("192.0.2.1:8585", ""), ("[fd7a:115c::1]:443", ""),
             ("-box.example.net", ""), ("box-.example.net", ""), ("a_b.example.net", ""), ("x" * 64 + ".net", ""),
             ("x" * 63 + ".net", "x" * 63), (".example.net", ""), ("boé.net", "")]:
    assert m(h) == w, (h, m(h), w)
A, D, T = "Agent Session Control", " · ", " · "
for args, w in [(("box.example.net",), ("box" + D + A, "box" + T + A)), (("box.example.net", "demo"), ("demo" + "@box" + D + A, "box" + T + "demo")),
                (("192.0.2.1",), (A, A)), (("192.0.2.1", "demo"), ("demo" + D + A, "demo" + T + A))]:
    assert dash.app_names(*args) == w, (args, dash.app_names(*args), w)
for n, w in [("demo", True), ("_x1.y-z", True), ("x" * 32, True), ("x" * 33, False), ("Demo", False), ("1demo", False),
             ("de mo", False), ("", False), ("démo", False)]:
    assert bool(dash.ACCOUNT_RE.fullmatch(n)) == w, n
import pwd
pwd.getpwuid = lambda uid: (_ for _ in ()).throw(KeyError(uid))
assert dash.account() == ""
pwd.getpwuid = lambda uid: type("P", (), {"pw_name": "Bad Name"})()
assert dash.account() == ""
pwd.getpwuid = lambda uid: type("P", (), {"pw_name": "demo"})()
assert dash.account() == "demo"' "$REPO" 2>"$T/err" \
	&& ok "the machine: a DNS name's first label (no IP address, no bad label); the account: a plain login name; the names put together" \
	|| bad "the machine: a DNS name's first label (no IP address, no bad label); the account: a plain login name; the names put together" "$(tail -3 "$T/err")"
# Escaped all the same (the patterns alone keep < & " out): given straight to the page's filling.
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import dash
n = "<b>&\"'"'"'"
assert dash.page("@TITLE@|@LABEL@", "t", n, n + "x") == "&lt;b&gt;&amp;&quot;&#x27;|&lt;b&gt;&amp;&quot;&#x27;x"
assert "<title>&lt;b&gt;&amp;&quot;&#x27;</title>" in dash.refused_page(n)' "$REPO" 2>"$T/err" \
	&& ok "the name is escaped in the page and the 403 page" || bad "the name is escaped in the page and the 403 page" "$(tail -3 "$T/err")"
}

case_state() {
echo "== state"
dash_up
tm new-session -d -s dev -c "$W" -- "$ASC_CLAUDE" --session-id "$SID" --name dev
pid=$(claude_in dev) || stop "a claude in dev"
s=$(state)
jq -e '.memory.avail_pct > 0 and .memory.total_kb > 0' <<<"$s" >/dev/null && ok "state: memory" || bad "state: memory" "state: no memory"
mem 32000000 16000000 8000000 2000000
jq -e '.memory.swap_total_kb == 8000000 and .memory.swap_free_kb == 2000000' <<<"$(state)" >/dev/null \
	&& ok "state: swap total and free, for the swap pill" || bad "state: swap total and free, for the swap pill" "state memory: $(state | jq -c .memory)"
mem 32000000 16000000
jq -e --arg s "$SID" '.active | map(select(.session_id == $s and .tmux == "dev")) | length == 1' <<<"$s" >/dev/null && ok "state: the running claude, not favorited" || bad "state: the running claude, not favorited" "state: active list wrong: $s"
jq -e '.top.mine | length > 0 and all(keys == ["mem_kb", "name"])' <<<"$s" >/dev/null && ok "state: own biggest processes, names and sizes only" || bad "state: own biggest processes, names and sizes only" "state: top processes wrong"
jq -e '(.top.users_kb | type == "number") and (.top.system_kb | type == "number") and (.top | has("others_kb") | not)' <<<"$s" >/dev/null \
	&& ok "state: other users and the system as two totals, no names" || bad "state: other users and the system as two totals, no names" "state top: $(jq -c '.top | del(.mine)' <<<"$s")"
mem 100000000 60000000
jq -e '(.top.mine_kb > 0) and (.top.mine_kb >= (.top.mine | map(.mem_kb) | add)) and (.top.users_kb >= 0) and (.top.system_kb >= 0)
	and (.top.users_kb + .top.system_kb + .top.mine_kb == 40000000)' <<<"$(state)" >/dev/null \
	&& ok "state: you, other users and the system add up to what is in use (never more than the machine has)" || bad "state: you, other users and the system add up to what is in use (never more than the machine has)" "state: $(state | jq -c '.top | del(.mine)')"
mem 100000000 99999990
jq -e '.top.users_kb == 0 and .top.system_kb == 0' <<<"$(state)" >/dev/null && ok "state: less in use than this user's own: the rest is 0, not below" || bad "state: less in use than this user's own: the rest is 0, not below" "state: below 0: $(state | jq -c '.top | del(.mine)')"
mem 100000000 60000000 8000000 2000000
jq -e '(.top.swap | keys == ["mine", "mine_kb", "system_kb", "users_kb"]) and (.top.swap.mine | all(keys == ["name", "swap_kb"]))
	and (.top.swap.mine_kb >= ((.top.swap.mine | map(.swap_kb) | add) // 0)) and (.top.swap.users_kb >= 0) and (.top.swap.system_kb >= 0)
	and (.top.swap.mine_kb + .top.swap.users_kb + .top.swap.system_kb == 6000000)' <<<"$(state)" >/dev/null \
	&& ok "state: swap by whom: your biggest in it (names and sizes only), you, other users and the system adding up to the swap in use" \
	|| bad "state: swap by whom: your biggest in it (names and sizes only), you, other users and the system adding up to the swap in use" "state: $(state | jq -c '.top.swap')"
mem 100000000 60000000 8000000 9000000; a=$(state | jq -c '[.top.swap.users_kb, .top.swap.system_kb]'); mem 100000000 60000000; b=$(state | jq -c '[.top.swap.users_kb, .top.swap.system_kb]')
[ "$a" = "[0,0]" ] && [ "$b" = "[0,0]" ] && ok "state: swap: more free than its total (a bad reading), or none: other users and the system 0, not below" \
	|| bad "state: swap: more free than its total (a bad reading), or none: other users and the system 0, not below" "more free: $a; none: $b"
python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import dash, live
me, U = 1001, {"1": 1001, "2": 1001, "3": 1001, "4": 1000, "5": 0, "6": 1002, "7": 1001, "8": 1001}
class St:
    def __init__(s, u): s.st_uid = u
def stat(p):
    d = p.rsplit("/", 1)[1]
    if d not in U: raise FileNotFoundError(p)
    return St(U[d])
os.getuid, os.stat, os.listdir = (lambda: me), stat, (lambda p: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "self"])
live.pss_swap_kb = lambda pid: {1: (300, 50), 2: (100, 0), 3: (200, 70), 7: (0, 40), 8: (500, 10)}[pid]
live.proc_stat = lambda pid: None if pid == 8 else ({1: "claude", 2: "node", 3: "python3", 7: "bash"}[pid], "S")
live.uid_mem_kb = lambda pid: {4: (1000, 1000, 30), 5: (0, 5000, 400), 6: (1002, 2000, 20)}[pid]
mem = {"total_kb": 100000, "avail_kb": 90000, "swap_total_kb": 10000, "swap_free_kb": 9000}
r = dash.top_processes(mem, n=2)
assert r == {"mine": [{"name": "claude", "mem_kb": 300}, {"name": "python3", "mem_kb": 200}], "mine_kb": 600, "users_kb": 3000, "system_kb": 6400,
             "swap": {"mine": [{"name": "python3", "swap_kb": 70}, {"name": "claude", "swap_kb": 50}], "mine_kb": 160, "users_kb": 50, "system_kb": 790}}, r
r = dash.top_processes(dict(mem, swap_free_kb=9900))
assert r["swap"]["mine_kb"] == 160 and r["swap"]["users_kb"] == 0 and r["swap"]["system_kb"] == 0, r["swap"]' "$REPO" 2>"$T/err" \
	&& ok "swap by whom: yours by fair share (a process in swap only, not in RAM, too; one gone: neither), other login users by their swap (not root's: the system's), the system the rest; your biggest first, n of them; less in use than yours: 0, not below" \
	|| bad "swap by whom: yours by fair share (a process in swap only, not in RAM, too; one gone: neither), other login users by their swap (not root's: the system's), the system the rest; your biggest first, n of them; less in use than yours: 0, not below" "$(tail -3 "$T/err")"
python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import dash
me = 1001
assert dash.users_kb([(1000, 5), (60000, 7), (me, 100), (0, 100), (999, 100), (60001, 100), (65534, 100), (100000, 100)], me) == 12
assert dash.users_kb([], me) == 0
assert dash.by_whom(10, 3, 2) == (2, 5) and dash.by_whom(10, 3, 100) == (7, 0) and dash.by_whom(10, 30, 5) == (0, 0)' "$REPO" 2>"$T/err" \
	&& ok "other users: login users only (1000 to 60000), not this user, root, system users, nobody or a container's subuids; at most the rest, the system the rest of it" \
	|| bad "other users: login users only (1000 to 60000), not this user, root, system users, nobody or a container's subuids; at most the rest, the system the rest of it" "$(tail -3 "$T/err")"
mkdir -p "$T/proc/1" "$T/proc/2" "$T/proc/3" "$T/proc/4" "$T/proc/6" "$T/proc/7"
printf 'Name:\tUid:\\t7\nUid:\t1000\t0\t0\t0\nRssFile:\t  9999 kB\nRssAnon:\t  2048 kB\nVmSwap:\t  512 kB\n' > "$T/proc/1/status"  # a name as the kernel escapes it
printf 'Name:\tkthreadd\nUid:\t0\t0\t0\t0\n' > "$T/proc/2/status"  # a kernel thread: no RssAnon
printf 'Name:\tx\n' > "$T/proc/3/status"; printf 'Name:\tx\nUid:\tx\n' > "$T/proc/4/status"
python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import live
p = sys.argv[2]
assert live.uid_mem_kb(1, p) == (1000, 2048, 512), live.uid_mem_kb(1, p)
assert live.uid_mem_kb(2, p) == (0, 0, 0), live.uid_mem_kb(2, p)
assert live.uid_mem_kb(3, p) is None and live.uid_mem_kb(4, p) is None and live.uid_mem_kb(5, p) is None
u = live.uid_mem_kb(os.getpid())
assert u and u[0] == os.getuid() and u[1] > 0 and u[2] >= 0, u' "$REPO" "$T/proc" 2>"$T/err" \
	&& ok "a process's real uid, own memory (RssAnon) and swap (VmSwap) from its status; 0 for a kernel thread; none unreadable or gone" \
	|| bad "a process's real uid, own memory (RssAnon) and swap (VmSwap) from its status; 0 for a kernel thread; none unreadable or gone" "$(tail -3 "$T/err")"
printf 'Rss:\t  900 kB\nPss:\t  600 kB\nPss_Anon:\t  1 kB\nSwap:\t  80 kB\nSwapPss:\t  40 kB\n' > "$T/proc/6/smaps_rollup"
printf 'Name:\tx\nUid:\t1000\t0\t0\t0\nVmSwap:\t  80 kB\n' > "$T/proc/6/status"
printf '1000 25 0 0 0 0 0\n' > "$T/proc/7/statm"; printf 'Name:\tx\nUid:\t1000\t0\t0\t0\nVmSwap:\t  64 kB\n' > "$T/proc/7/status"
python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); from asc import live
p, page = sys.argv[2], os.sysconf("SC_PAGE_SIZE") // 1024
assert live.pss_swap_kb(6, p) == (600, 40), live.pss_swap_kb(6, p)
assert live.pss_swap_kb(7, p) == (25 * page, 64), live.pss_swap_kb(7, p)
with open(p + "/6/smaps_rollup", "w") as f: f.write("Pss:\t  600 kB\nSwapPss:\t  x kB\n")
assert live.pss_swap_kb(6, p) == (0, 80), live.pss_swap_kb(6, p)
assert live.pss_swap_kb(9, p) == (0, 0)
k, s = live.pss_swap_kb(os.getpid())
assert k > 0 and s >= 0 and live.pss_kb(os.getpid()) > 0' "$REPO" "$T/proc" 2>"$T/err" \
	&& ok "your process's fair share of memory and of swap (Pss, SwapPss); smaps_rollup unreadable or half read: its RSS and its status' VmSwap; gone: 0" \
	|| bad "your process's fair share of memory and of swap (Pss, SwapPss); smaps_rollup unreadable or half read: its RSS and its status' VmSwap; gone: 0" "$(tail -3 "$T/err")"
mem 32000000 16000000
jq -e '.server == true' <<<"$s" >/dev/null && ok "state: the tmux server is up" || bad "state: the tmux server is up" "state: server not seen"
}

case_actions_token() {
echo "== actions: token, origin, body"
dash_up; dev_up
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H "Origin: https://$HOST" -H 'Content-Type: application/json' --data '{"action":"fav","ref":"'"$pid"'"}' http://x/api/action)
[ "$r" = 403 ] && ok "a POST without the token: 403" || bad "a POST without the token: 403" "a POST without the token: $r"
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H "Origin: https://evil.example" -H @<(printf 'X-Asctl-Token: %s\n' "$TOK") -H 'Content-Type: application/json' --data '{"action":"fav","ref":"'"$pid"'"}' http://x/api/action)
[ "$r" = 403 ] && ok "a POST from another origin: 403" || bad "a POST from another origin: 403" "a POST from another origin: $r"
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H @<(printf 'X-Asctl-Token: %s\n' "$TOK") -H 'Content-Type: application/json' --data '{"action":"fav","ref":"'"$pid"'"}' http://x/api/action)
[ "$r" = 403 ] && ok "a POST with no origin: 403" || bad "a POST with no origin: 403" "a POST with no origin: $r"
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H "Origin: https://$HOST" -H @<(printf 'X-Asctl-Token: %s\n' "$TOK") --data '{"action":"fav"}' http://x/api/action)
[ "$r" = 415 ] && ok "a form POST (not JSON): 415" || bad "a form POST (not JSON): 415" "a form POST: $r"
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H "Origin: https://$HOST" -H @<(printf 'X-Asctl-Token: %s\n' "$TOK") -H 'Content-Type: application/json' --data "$(head -c 5000 /dev/zero | tr '\0' x)" http://x/api/action)
[ "$r" = 413 ] && ok "a body over 4 KB: 413" || bad "a body over 4 KB: 413" "a big body: $r"
[ "$(post '{"action":"fav","ref":"--help"}' | tail -1)" = 400 ] && ok "a ref that is no pid or id: 400" || bad "a ref that is no pid or id: 400" "a bad ref accepted"
[ "$(post '{"action":"on","id":"12; rm"}' | tail -1)" = 400 ] && ok "an id that is not 4 digits: 400" || bad "an id that is not 4 digits: 400" "a bad id accepted"
[ "$(post '{"action":"exec","id":"1234"}' | tail -1)" = 400 ] && ok "an unknown action: 400" || bad "an unknown action: 400" "an unknown action accepted"
r=$(dc -w '%{http_code}' -o /dev/null -X POST -H "Origin: https://$HOST" -H "X-Asctl-Token: tökén" -H 'Content-Type: application/json' --data '{}' http://x/api/action)
[ "$r" = 403 ] && ok "a token with non-ASCII bytes: 403 (no crash)" || bad "a token with non-ASCII bytes: 403 (no crash)" "a non-ASCII token: $r"
[ "$(post '[1]' | tail -1)" = 400 ] && ok "a body that is not an object: 400" || bad "a body that is not an object: 400" "a non-object body accepted"
}

case_actions_fav() {
echo "== actions: favorite, off, on, mode, rename, forget"
dash_up; dev_up
out=$(post '{"action":"fav","ref":"'"$pid"'","name":"das"}')
[ "$(tail -1 <<<"$out")" = 200 ] && ok "fav by pid" || bad "fav by pid" "fav failed: $out"
id=$(state | jq -r '.favorites[0].id4'); TM="das-$id"
s=$(state)
jq -e --arg i "$id" '.favorites[0] | .tmux == "das-\($i)" and .state == "on" and .status == "idle" and .mem_kb > 0' <<<"$s" >/dev/null && ok "state: the favorite, on, idle, its memory" || bad "state: the favorite, on, idle, its memory" "state: favorite wrong: $(jq -c '.favorites[0]' <<<"$s")"
jq -e '.active | length == 0' <<<"$s" >/dev/null && ok "state: no longer in the not-favorited list" || bad "state: no longer in the not-favorited list" "state: still listed as not favorited"
pp=$(tm list-panes -t "=das-$id:" -F '#{pane_pid}'); rss=$(ps -o rss= -p "$pp" --ppid "$pp" | awk '{ s += $1 } END { print s }')
jq -e --argjson r "${rss:-0}" '.favorites[0].mem_kb > 0 and .favorites[0].mem_kb < $r' <<<"$s" >/dev/null && ok "state: memory is PSS (shared pages split), under the tree's RSS" || bad "state: memory is PSS (shared pages split), under the tree's RSS" "state: memory $(jq '.favorites[0].mem_kb' <<<"$s") vs RSS $rss"
jq -e '.favorites[0] | .mode_used == null and .mode_next == "auto"' <<<"$s" >/dev/null && ok "state: the mode used (none in a transcript) and the next start's" || bad "state: the mode used (none in a transcript) and the next start's" "state: modes: $(jq -c '.favorites[0] | {mode_used, mode_next}' <<<"$s")"
mkdir -p "$HOME/.claude/projects/-w"; tr="$HOME/.claude/projects/-w/$SID.jsonl"
printf '{"type":"permission-mode","permissionMode":"auto","sessionId":"%s"}\n' "$SID" > "$tr"
state | jq -e '.favorites[0].mode_used == "auto"' >/dev/null && ok "state: the mode used, read from the transcript" || bad "state: the mode used, read from the transcript" "state: mode not read from the transcript"
printf '{"type":"permission-mode","permissionMode":"acceptEdits","sessionId":"%s"}\n' "$SID" >> "$tr"
state | jq -e '.favorites[0] | .mode_used == "acceptEdits" and .mode_next == "acceptEdits"' >/dev/null \
	&& ok "state: the mode claude switched to (the transcript read again when it changes)" || bad "state: the mode claude switched to (the transcript read again when it changes)" "state: mode stale: $(state | jq -c '.favorites[0] | {mode_used, mode_next}')"
rm -f "$tr"
jq -e --arg l "$LOGIN" --arg h "$HOME" '.login == $l and .home == $h and .favorites[0].rc_live == false' <<<"$s" >/dev/null && ok "state: the login, the home folder, remote control not live" || bad "state: the login, the home folder, remote control not live" "state: login, home or rc_live wrong: $(jq -c '{login, home, rc_live: .favorites[0].rc_live}' <<<"$s")"
touch "$HOME/fake-rc" "$HOME/fake-wait"; flagged
state | jq -e '.favorites[0] | .rc_live == true and .status == "waiting" and .busy == "" and .waiting_for == "dialog open" and (.status_at | type) == "number"' >/dev/null && ok "state: remote control live, waiting (not busy), why and since when" || bad "state: remote control live, waiting (not busy), why and since when" "state: rc_live/waiting wrong: $(state | jq -c '.favorites[0] | {rc_live, status, busy}')"
rm -f "$HOME/fake-rc" "$HOME/fake-wait"; flagged
touch "$HOME/fake-task"; flagged
state | jq -e '.favorites[0] | .status == "busy" and .task == "runs a command" and .status_at == null and (.busy | test("runs a command"))' >/dev/null \
	&& ok "state: an idle claude that runs a command (a background one too) is working" || bad "state: an idle claude that runs a command (a background one too) is working" "state: task not shown: $(state | jq -c '.favorites[0] | {status, task, busy}')"
rm -f "$HOME/fake-task"; flagged
state | jq -e '.favorites[0] | .status == "idle" and .task == ""' >/dev/null && ok "state: idle again once the command ended" || bad "state: idle again once the command ended" "state: still working after the command"
touch "$HOME/fake-busy"; flagged
out=$(post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'"}')
[ "$(tail -1 <<<"$out")" = 409 ] && seen 'busy: claude is working' <<<"$out" && ok "off refused while busy, with the reason" || bad "off refused while busy, with the reason" "off while busy: $out"
state | jq -e '.favorites[0].busy | test("is working")' >/dev/null && ok "state: busy reason shown" || bad "state: busy reason shown" "state: no busy reason"
rm -f "$HOME/fake-busy"; flagged
[ "$(post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'"}' | tail -1)" = 200 ] && ok "off" || bad "off" "off failed"
state | jq -e '.favorites[0].state == "off"' >/dev/null && ok "state: off" || bad "state: off" "state: not off"
# an action of asctl's running on it: its marker (asc/cli.py mark_of), here one of this shell's
MD="$HOME/.local/state/agent-session-control/mark"; mkdir -p "$MD"
mkm() { printf '{"word":"stopping","pid":%s,"start":"%s","at":%s}\n' "$1" "$(awk '{sub(/.*\) /, ""); print $20}' /proc/$$/stat)" "$(date +%s)" > "$MD/$id"; }
mkm $$; sm=$(state); sleep 0 & dp=$!; wait "$dp"; mkm "$dp"
jq -e '.favorites[0] | .mark == "stopping" and .state == "off"' <<<"$sm" >/dev/null && state | jq -e '.favorites[0].mark == ""' >/dev/null \
	&& ok "state: an action of asctl's running on it, beside its state; none once that asctl ended" || bad "state: an action of asctl's running on it, beside its state; none once that asctl ended" "mark: $(jq -c '.favorites[0] | {state, mark}' <<<"$sm")"
rm -f "$MD/$id"
[ "$(post '{"action":"mode","id":"'"$id"'","tmux":"'"$TM"'","mode":"skip"}' | tail -1)" = 400 ] && ok "mode skip from the page: refused" || bad "mode skip from the page: refused" "mode skip from the page accepted"
[ "$(jq -r ".entries[\"$id\"].mode" "$HOME/.local/state/agent-session-control/registry.json")" = auto ] && ok "the mode stayed auto" || bad "the mode stayed auto" "the mode changed"
[ "$(post '{"action":"mode","id":"'"$id"'","tmux":"'"$TM"'","mode":"manual"}' | tail -1)" = 200 ] && ok "mode manual from the page" || bad "mode manual from the page" "mode manual failed"
asctl mode "$id" skip >/dev/null
[ "$(post '{"action":"on","id":"'"$id"'","tmux":"'"$TM"'"}' | tail -1)" = 200 ] && ok "on (a favorite in skip still starts from the page)" || bad "on (a favorite in skip still starts from the page)" "on failed"
lastargs | seen -- '--permission-mode bypassPermissions' && ok "started with its skip mode" || bad "started with its skip mode" "skip not passed: $(lastargs)"
touch "$HOME/fake-busy"; flagged
[ "$(post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'","force":"yes"}' | tail -1)" = 409 ] && ok "force only when it is true (\"yes\" is not)" || bad "force only when it is true (\"yes\" is not)" "force taken from a non-boolean"
[ "$(post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'","force":true}' | tail -1)" = 200 ] && ok "off with force while busy" || bad "off with force while busy" "off --force failed"
rm -f "$HOME/fake-busy"
[ "$(post '{"action":"rename","id":"'"$id"'","tmux":"'"$TM"'","name":"Bad Name"}' | tail -1)" = 400 ] && ok "rename to a bad name: 400" || bad "rename to a bad name: 400" "a bad name accepted"
asctl mode "$id" auto >/dev/null
[ "$(post '{"action":"on","id":"'"$id"'","tmux":"'"$TM"'"}' | tail -1)" = 200 ] && ok "on from the page, before the renames" || bad "on from the page, before the renames" "on before the rename failed"
state | jq -e --arg t "$TM" '.favorites[0] | .claude_name == $t and .claude_name_kept == false' >/dev/null && ok "state: the name its claude goes by" || bad "state: the name its claude goes by" "state: claude_name: $(state | jq -c '.favorites[0].claude_name')"
touch "$HOME/fake-peer-name"; flagged
state | jq -e '.favorites[0].claude_name_kept == true' >/dev/null && ok "state: a name claude keeps from its own job record (a restart does not change it)" || bad "state: a name claude keeps from its own job record (a restart does not change it)" "state: claude_name_kept not set"
rm -f "$HOME/fake-peer-name"; flagged
pid0=$(state | jq '.favorites[0].pid')
out=$(post '{"action":"rename","id":"'"$id"'","tmux":"'"$TM"'","name":"db"}')
[ "$(tail -1 <<<"$out")" = 200 ] && seen -F 'claude too; no claude.ai title (its remote control is off)' <<<"$out" && state | jq -e --argjson p "$pid0" '.favorites[0] | (.tmux | startswith("db-")) and .claude_name == .tmux and .pid == $p' >/dev/null \
	&& ok "rename from the page: the same claude takes the name (/rename)" || bad "rename from the page: the same claude takes the name (/rename)" "rename: $out / $(state | jq -c '.favorites[0] | {tmux, claude_name, pid}')"
TM="db-$id"
touch "$HOME/fake-busy"; flagged
post '{"action":"rename","id":"'"$id"'","tmux":"'"$TM"'","name":"db2"}' >/dev/null; TM="db2-$id"
state | jq -e --arg t "db-$id" '.favorites[0].claude_name == $t' >/dev/null && ok "rename while busy: claude's name not changed" || bad "rename while busy: claude's name not changed" "rename while busy changed claude's name"
rm -f "$HOME/fake-busy"; flagged
out=$(post '{"action":"rename","id":"'"$id"'","tmux":"'"$TM"'","name":"db2"}')
seen -F 'claude too; no claude.ai title (its remote control is off)' <<<"$out" && state | jq -e --arg t "$TM" '.favorites[0].claude_name == $t' >/dev/null \
	&& ok "rename to the same name sends it to a claude that goes by another (renamed while busy)" || bad "rename to the same name sends it to a claude that goes by another (renamed while busy)" "same-name rename: $out"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'"}')
[ "$(tail -1 <<<"$out")" = 400 ] && seen 'needs expect: outside, duplicate or ended' <<<"$out" && [ "$(state | jq '.favorites[0].pid')" = "$pid0" ] \
	&& ok "restart from the page names the state it saw (none: refused, left alone)" || bad "restart from the page names the state it saw (none: refused, left alone)" "page restart, no expect: $out"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'","expect":"on"}')
[ "$(tail -1 <<<"$out")" = 400 ] && [ "$(state | jq '.favorites[0].pid')" = "$pid0" ] \
	&& ok "restart from the page never restarts a claude idle in its tmux session (expect on: refused)" || bad "restart from the page never restarts a claude idle in its tmux session (expect on: refused)" "page restart, expect on: $out"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'","expect":"outside"}')
[ "$(tail -1 <<<"$out")" = 409 ] && seen 'it changed since the page showed it: now on, its claude in its tmux session; nothing was done' <<<"$out" && [ "$(state | jq '.favorites[0].pid')" = "$pid0" ] \
	&& ok "restart from the page of a state since changed (outside, now in its tmux session): refused, left alone" || bad "restart from the page of a state since changed (outside, now in its tmux session): refused, left alone" "page restart, state changed: $out"
post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'","force":true}' >/dev/null
# its claude in a Claude Code background session, outside its tmux session
fsid=$(state | jq -r '.favorites[0].session_id')
( exec -a claude "$FAKE_BASH" -c 'trap "exit 143" TERM; sleep 300 & wait' ) >/dev/null 2>&1 & bgp=$!; sleep 0.3
bgfile() { printf '{"pid":%s,"sessionId":"%s","cwd":"/","procStart":"%s","kind":"bg","jobId":"ffff0001","status":"%s"}\n' \
	"$bgp" "$fsid" "$(awk '{ sub(/.*\) /, ""); print $20 }' "/proc/$bgp/stat")" "$1" > "$HOME/.claude/sessions/$bgp.json"; }
bgfile busy
state | jq -e '.favorites[0] | (.state | startswith("on (outside")) and .outside.how == "background"
	and .outside.text == "a Claude Code background session (job ffff0001)" and .outside.busy == "its claude is working"' >/dev/null \
	&& ok "state: a claude outside its tmux session says where it runs, and why a move in waits" || bad "state: a claude outside its tmux session says where it runs, and why a move in waits" "state outside: $(state | jq -c '.favorites[0] | {state, outside}')"
bgfile idle
state | jq -e '.favorites[0].outside.busy == ""' >/dev/null && ok "state: outside and idle: nothing to wait for" || bad "state: outside and idle: nothing to wait for" "state outside idle: $(state | jq -c '.favorites[0].outside')"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'","expect":"outside"}')
# shellcheck disable=SC2329  # called by poll
fav_on() { state | jq -e '.favorites[0].state == "on"' >/dev/null; }
[ "$(tail -1 <<<"$out")" = 200 ] && poll 4 fav_on && ! kill -0 "$bgp" 2>/dev/null && state | jq -e '.favorites[0] | .state == "on" and .outside == null' >/dev/null \
	&& ok "restart in tmux from the page: the background session stopped, its claude now in its tmux session" || bad "restart in tmux from the page: the background session stopped, its claude now in its tmux session" "page restart outside: $out / $(state | jq -c '.favorites[0] | {state, outside}')"
wait "$bgp" 2>/dev/null; rm -f "$HOME/.claude/sessions/$bgp.json"
post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'","force":true}' >/dev/null
ev=$(dc "http://x/api/events?id=$id")
jq -e '.keep == 200 and (.events | length > 5) and ([.events[] | select(.kind != "mode") | .by] | all(. == "page"))
	and any(.events[]; .kind == "mode" and .by == "cli")
	and ([.events[].kind] | index("fav") and index("off") and index("on") and index("rename") and index("refused"))
	and .events[0].kind == "off"' <<<"$ev" >/dev/null && ok "events: the page's actions by page (asctl's own by cli), newest first" || bad "events: the page's actions by page (asctl's own by cli), newest first" "events: $(jq -c '[.events[] | [.kind, .by]]' <<<"$ev")"
[ "$(post '{"action":"forget","id":"'"$id"'","tmux":"'"$TM"'"}' | tail -1)" = 200 ] && state | jq -e '.favorites | length == 0' >/dev/null && ok "forget" || bad "forget" "forget failed"
dc "http://x/api/events?id=$id" | jq -e '.events == []' >/dev/null && ok "events of an id: none from before its forget (an earlier favorite's)" || bad "events of an id: none from before its forget (an earlier favorite's)" "events after forget: $(dc "http://x/api/events?id=$id" | jq -c '[.events[].kind]')"
dc "http://x/api/events" | jq -e '(.events | length > 5) and .events[0].kind == "forget"' >/dev/null && ok "events: all of them without an id" || bad "events: all of them without an id" "events: all"
[ "$(dc -o /dev/null -w '%{http_code}' "http://x/api/events?id=12")" = 400 ] && ok "events: a bad id is 400" || bad "events: a bad id is 400" "events: bad id accepted"
}

case_actions_restart() {
echo "== actions: Restart in tmux of a Duplicate, and of a claude that ended with its tmux session up"
dash_up; dev_up
mkdir -p "$HOME/.claude/projects/-w"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SID" > "$HOME/.claude/projects/-w/$SID.jsonl"
post '{"action":"fav","ref":"'"$pid"'","name":"rs"}' >/dev/null
id=$(state | jq -r '.favorites[0].id4'); TM="rs-$id"
post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'"}' >/dev/null; post '{"action":"on","id":"'"$id"'","tmux":"'"$TM"'"}' >/dev/null
p0=$(claude_in "$TM") || stop "its claude in its tmux session, started by asctl"
tm new-session -d -s cpy -c "$W" -- "$ASC_CLAUDE" --resume "$SID"
p1=$(claude_in cpy) || stop "a copy in cpy"
state | jq -e --arg t "$TM" --argjson a "$p0" --argjson b "$p1" '.favorites[0] | .state == "duplicate" and .again == null
	and (.copies | length == 2 and any(.[]; .pid == $a and .where == "its tmux session \($t)" and .busy == "") and any(.[]; .pid == $b and .where == "tmux session cpy" and .busy == ""))' >/dev/null \
	&& ok "state: a Duplicate lists each copy, where it runs and whether it is busy" || bad "state: a Duplicate lists each copy, where it runs and whether it is busy" "dup state: $(state | jq -c '.favorites[0] | {state, copies, again}')"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'","expect":"duplicate"}')
pn=$(claude_in "$TM") && [ "$(tail -1 <<<"$out")" = 200 ] && ! kill -0 "$p0" 2>/dev/null && ! kill -0 "$p1" 2>/dev/null \
	&& state | jq -e '.favorites[0] | .state == "on" and .copies == null and .claudes == 1' >/dev/null \
	&& ok "Restart in tmux of a Duplicate from the page: both ended, one on in its tmux session" || bad "Restart in tmux of a Duplicate from the page: both ended, one on in its tmux session" "page dup restart: $out / $(state | jq -c '.favorites[0] | {state, copies}')"
kill -KILL "$pn"
# shellcheck disable=SC2329  # called by poll
gone() { state | jq -e '.favorites[0].state | startswith("ended by a signal")' >/dev/null; }
poll 5 gone || stop "its claude ended by a signal"
state | jq -e '.favorites[0] | .again == "" and .copies == null' >/dev/null && ok "state: ended, its tmux session up: claude can start again in its pane (again: \"\")" || bad "state: ended, its tmux session up: claude can start again in its pane (again: \"\")" "again: $(state | jq -c '.favorites[0] | {state, again}')"
tm split-window -t "=$TM:"
state | jq -e '.favorites[0].again == "its tmux session has 2 panes"' >/dev/null && ok "state: ended, two panes: why claude cannot start again there" || bad "state: ended, two panes: why claude cannot start again there" "again: $(state | jq -c '.favorites[0] | {state, again}')"
tm kill-pane -t "=$TM:.1"
out=$(post '{"action":"restart","id":"'"$id"'","tmux":"'"$TM"'","expect":"ended"}')
pn=$(claude_in "$TM") && [ "$(tail -1 <<<"$out")" = 200 ] && state | jq -e '.favorites[0].state == "on"' >/dev/null \
	&& ok "Restart in tmux from the page of a claude that ended: on again in its pane" || bad "Restart in tmux from the page of a claude that ended: on again in its pane" "page ended restart: $out / $(state | jq -c '.favorites[0].state')"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import dash
for f in (True, None):
    print(" ".join(dash.action_argv({"action": "restart", "id": sys.argv[2], "tmux": sys.argv[3], "expect": "ended", "force_memory": f})))' "$REPO" "$id" "$TM" \
	| tr '\n' '|' | seen -xF "restart $TM --expect ended --force-memory|restart $TM --expect ended|" && ok "Restart in tmux past the memory gate: only when the page asks (force_memory)" || bad "Restart in tmux past the memory gate: only when the page asks (force_memory)" "argv not as expected"
post '{"action":"off","id":"'"$id"'","tmux":"'"$TM"'","force":true}' >/dev/null
post '{"action":"forget","id":"'"$id"'","tmux":"'"$TM"'"}' >/dev/null
}

case_actions_new() {
echo "== actions: a new session in a folder pasted by path"
dash_up
mkdir -p "$HOME/web" "$HOME/fresh2"; printf '%s\n' "$HOME/web" >> "$HOME/fake-trusted"
n0=$(state | jq '.favorites | length')
out=$(post '{"action":"new","name":"web","path":5}')
[ "$(tail -1 <<<"$out")" = 400 ] && seen "the folder must be a path of 1 to 4096 characters" <<<"$out" && ok "new: the path must be text" || bad "new: the path must be text" "a number taken as a path: $out"
[ "$(post '{"action":"new","name":"web","path":"'"$HOME"'/web","mode":"manual"}' | tail -1)" = 400 ] && ok "new from the page: auto mode only (manual refused)" || bad "new from the page: auto mode only (manual refused)" "manual taken from the page"
out=$(post '{"action":"new","path":"'"$HOME"'/web"}')
[ "$(tail -1 <<<"$out")" = 400 ] && seen "new needs name" <<<"$out" && ok "new: a name is needed" || bad "new: a name is needed" "no name: $out"
[ "$(post '{"action":"new","name":"web","path":"'"$HOME"'/web","rc":"yes"}' | tail -1)" = 400 ] && ok "new: rc only when it is true (\"yes\" is not)" || bad "new: rc only when it is true (\"yes\" is not)" "rc taken from a non-boolean"
[ "$(post '{"action":"new","path":"'"$HOME"'/web","name":"Bad Name"}' | tail -1)" = 400 ] && ok "new: a bad name refused" || bad "new: a bad name refused" "a bad name taken"
out=$(post '{"action":"new","name":"x","path":"-x"}')
[ "$(tail -1 <<<"$out")" = 409 ] && seen 'is not an absolute path' <<<"$out" && ok "new: a path starting with - stays a path" || bad "new: a path starting with - stays a path" "a dash path: $out"
# trust sent with new is not passed on: its claude waits at the prompt all the same
out=$(post '{"action":"new","name":"fresh2","path":"'"$HOME"'/fresh2","trust":true}')
idn=$(jq -r --arg c "$HOME/fresh2" '.entries[] | select(.cwd == $c) | .id4' "$REG")
[ "$(tail -1 <<<"$out")" = 200 ] && [ -n "$idn" ] && seen "waiting: fresh2-$idn: its claude waits: Claude Code asks whether to trust $HOME/fresh2" <<<"$out" \
	&& state | jq -e --arg i "$idn" '.favorites[] | select(.id4 == $i) | .state == "waiting for trust"' >/dev/null && ! seen -xF "$HOME/fresh2" "$HOME/fake-trusted" \
	&& ok "new from the page, an untrusted folder: made, its claude waiting for trust, nothing answered" || bad "new from the page, an untrusted folder: made, its claude waiting for trust, nothing answered" "untrusted: $out"
out=$(post '{"action":"trust","id":"'"$idn"'","tmux":"fresh2-'"$idn"'"}')
[ "$(tail -1 <<<"$out")" = 200 ] && state | jq -e --arg i "$idn" '.favorites[] | select(.id4 == $i) | .state == "on"' >/dev/null \
	&& seen -xF "$HOME/fresh2" "$HOME/fake-trusted" && lastargs | seen -- "--session-id " \
	&& ok "trust from the page: the prompt answered for its folder, on, started as new" || bad "trust from the page: the prompt answered for its folder, on, started as new" "trust: $out"
post '{"action":"off","force":true,"id":"'"$idn"'","tmux":"fresh2-'"$idn"'"}' >/dev/null
post '{"action":"forget","id":"'"$idn"'","tmux":"fresh2-'"$idn"'"}' >/dev/null
# trusted, then Claude Code asks something asctl does not answer: the card says what
mkdir -p "$HOME/fresh3"; printf '{"mcpServers":{"supa":{}}}\n' > "$HOME/fresh3/.mcp.json"; printf '%s\n' supa other > "$HOME/fake-mcp-many"  # other: not of .mcp.json, never answered
post '{"action":"new","name":"fresh3","path":"'"$HOME"'/fresh3"}' >/dev/null
idp=$(jq -r --arg c "$HOME/fresh3" '.entries[] | select(.cwd == $c) | .id4' "$REG")
out=$(post '{"action":"trust","id":"'"$idp"'","tmux":"fresh3-'"$idp"'"}'); rm -f "$HOME/fake-mcp" "$HOME/fake-mcp-many"
[ "$(tail -1 <<<"$out")" = 200 ] && seen "Claude Code asks: '2 new MCP servers found in this project'" <<<"$out" \
	&& state | jq -e --arg i "$idp" '.favorites[] | select(.id4 == $i) | .state == "waiting at a prompt" and .prompt == "2 new MCP servers found in this project"' >/dev/null \
	&& state | jq -e '[.favorites[] | select(.state != "waiting at a prompt") | .prompt] | all(. == "")' >/dev/null \
	&& ok "trust from the page, then another prompt: waiting at a prompt, what it asks in the state" || bad "trust from the page, then another prompt: waiting at a prompt, what it asks in the state" "trust: $out / $(state | jq -c '.favorites[] | {state, prompt}')"
post '{"action":"off","force":true,"id":"'"$idp"'","tmux":"fresh3-'"$idp"'"}' >/dev/null
post '{"action":"forget","id":"'"$idp"'","tmux":"fresh3-'"$idp"'"}' >/dev/null
rm -f "$HOME/fake-mcp-done"
}

case_past() {
echo "== past conversations"
dash_up
P1=22222222-3333-4444-8555-666666666666 P2=33333333-4444-4555-8666-777777777777
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n{"type":"custom-title","customTitle":"first name"}\n{"type":"custom-title","customTitle":"<b>Old</b> & talk"}\n{"type":"ai-title","aiTitle":"not this"}\n' "$W" "$P1" > "$(pdir "$W")/$P1.jsonl"
{ printf '{"type":"user","cwd":"/srv/api","sessionId":"%s"}\n' "$P2"; head -c 200000 /dev/zero | tr '\0' ' '; printf '\n{"type":"agent-name","agentName":"api work"}\n'; } > "$(pdir /srv/api)/$P2.jsonl"
touch -d '1 hour ago' "$(pdir /srv/api)/$P2.jsonl"
P4=44444444-5555-4666-8777-000000000004
printf '{"type":"user","cwd":"/srv/x","sessionId":"%s"}\n{"type":"ai-title","aiTitle":"Old summary"}\n{"type":"ai-title","aiTitle":"Earlyoom setup"}\n' "$P4" > "$(pdir /srv/x)/$P4.jsonl"
touch -d '2 hours ago' "$(pdir /srv/x)/$P4.jsonl"
# started in $W, its shell then in a subfolder; and one kept where none of its folders is named
P5=55555555-6666-4777-8888-000000000005 P6=55555555-6666-4777-8888-000000000006
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n{"type":"user","cwd":"%s/tests","sessionId":"%s"}\n' "$W" "$P5" "$W" "$P5" > "$(pdir "$W")/$P5.jsonl"
mkdir -p "$HOME/.claude/projects/-x"; printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$P6" > "$HOME/.claude/projects/-x/$P6.jsonl"
touch -d '3 hours ago' "$(pdir "$W")/$P5.jsonl" "$HOME/.claude/projects/-x/$P6.jsonl"
pj=$(dc "http://x/api/past")
jq -e --arg a "$P1" --arg b "$P2" '[.past[].session_id] | index($a) < index($b)' <<<"$pj" >/dev/null && ok "past: newest first" || bad "past: newest first" "past: order wrong: $pj"
jq -e --arg a "$P1" '.past[] | select(.session_id == $a) | .title == "<b>Old</b> & talk"' <<<"$pj" >/dev/null && ok "past: the latest title, sent as raw text (the page sets it as text)" || bad "past: the latest title, sent as raw text (the page sets it as text)" "past: title changed"
jq -e --arg b "$P2" '.past[] | select(.session_id == $b) | .title == "api work" and .cwd == "/srv/api"' <<<"$pj" >/dev/null && ok "past: title from the end of a big transcript, folder from its start" || bad "past: title from the end of a big transcript, folder from its start" "past: big transcript read wrong"
jq -e --arg e "$P5" --arg w "$W" '.past[] | select(.session_id == $e) | .cwd == $w and .gone == false' <<<"$pj" >/dev/null && ok "past: the folder it was started in, not a subfolder its shell went to" || bad "past: the folder it was started in, not a subfolder its shell went to" "past: $(jq -c --arg e "$P5" '.past[] | select(.session_id == $e)' <<<"$pj")"
jq -e --arg a "$P1" --arg b "$P2" '[.past[] | select(.session_id == $a or .session_id == $b) | .gone] == [false, true]' <<<"$pj" >/dev/null && ok "past: a folder that no longer exists is marked gone" || bad "past: a folder that no longer exists is marked gone" "past: gone wrong: $pj"
jq -e --arg f "$P6" '.past[] | select(.session_id == $f) | .cwd == "" and .gone == false' <<<"$pj" >/dev/null && ok "past: none of its folders named where it is kept: not known (never a guess), not gone" || bad "past: none of its folders named where it is kept: not known (never a guess), not gone" "past: $(jq -c --arg f "$P6" '.past[] | select(.session_id == $f)' <<<"$pj")"
jq -e --arg d "$P4" '.past[] | select(.session_id == $d) | .title == "Earlyoom setup"' <<<"$pj" >/dev/null && ok "past: without a title given, claude's own (the last ai-title)" || bad "past: without a title given, claude's own (the last ai-title)" "past: ai-title not used"
jq -e '.past | length == 2' <<<"$(dc "http://x/api/past?q=SRV")" >/dev/null && ok "past: search by folder, any case" || bad "past: search by folder, any case" "past: search wrong"
tm new-session -d -s dev2 -c "$W" -- "$ASC_CLAUDE" --resume "$P2"
claude_in dev2 >/dev/null || stop "a claude in dev2"
asctl fav "$P1" >/dev/null
pj=$(dc "http://x/api/past")
jq -e --arg b "$P2" '[.past[].session_id] | index($b) == null' <<<"$pj" >/dev/null && ok "past: a running conversation is not listed" || bad "past: a running conversation is not listed" "past: a running one listed"
jq -e --arg a "$P1" '[.past[].session_id] | index($a) == null' <<<"$pj" >/dev/null && ok "past: a favorite is not listed" || bad "past: a favorite is not listed" "past: a favorite listed"
state | jq -e --arg b "$P2" '.active[] | select(.session_id == $b) | .name == "api work" and (.claude_name | endswith("-1a"))' >/dev/null && ok "a running claude with a made-up name goes by its title" || bad "a running claude with a made-up name goes by its title" "active: made-up name shown: $(state | jq -c .active)"
tm new-session -d -s dev4 -c "$W" -- "$ASC_CLAUDE" --resume "$P4" --name given
claude_in dev4 >/dev/null || stop "a claude in dev4"
state | jq -e --arg d "$P4" '.active[] | select(.session_id == $d) | .name == "given"' >/dev/null && ok "a name given to claude stays, over its title" || bad "a name given to claude stays, over its title" "active: a given name replaced: $(state | jq -c .active)"
tm kill-session -t =dev4
}

case_client() {
echo "== the client must be another machine"
dash_up
nox() { curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H "Tailscale-User-Login: $LOGIN" -H "Host: localhost" -H "$XFH" "$@" http://x/api/state; }
myip=$(ip -j addr show | jq -r '[.[].addr_info[].local] | map(select(startswith("127.") or . == "::1" | not)) | .[0]')
[ "$(nox)" = 403 ] && ok "no X-Forwarded-For: 403" || bad "no X-Forwarded-For: 403" "no X-Forwarded-For let in"
[ "$(nox -H 'X-Forwarded-For: 127.0.0.1')" = 403 ] && ok "from loopback: 403" || bad "from loopback: 403" "loopback let in"
[ "$(nox -H 'X-Forwarded-For: ::ffff:127.0.0.1')" = 403 ] && ok "from loopback as IPv4-mapped IPv6: 403" || bad "from loopback as IPv4-mapped IPv6: 403" "mapped loopback let in"
[ "$myip" = 192.0.2.77 ] && [ "$(nox -H "X-Forwarded-For: $myip")" = 403 ] && ok "from one of this machine's own addresses: 403" || bad "from one of this machine's own addresses: 403" "this machine's own address let in ($myip)"
[ "$(nox -H "X-Forwarded-For: 192.0.2.10, $myip")" = 403 ] && ok "a client's own entry first does not hide that the last is this machine" || bad "a client's own entry first does not hide that the last is this machine" "the first entry was trusted"
[ "$(nox -H "X-Forwarded-For: 127.0.0.1, 192.0.2.10")" = 200 ] && ok "the last entry decides (another machine: 200)" || bad "the last entry decides (another machine: 200)" "the last entry not used"
[ "$(nox -H "$XFF" -H "$XFF")" = 403 ] && ok "X-Forwarded-For twice: 403" || bad "X-Forwarded-For twice: 403" "a doubled X-Forwarded-For let in"
[ "$(nox -H 'X-Forwarded-For: nonsense')" = 403 ] && ok "a bad address: 403" || bad "a bad address: 403" "a bad address let in"
}

case_operator() {
echo "== the Tailscale operator"
fresh; dash_conf; tmux_up
# Restart (the setting is cached 30 s), then the status of a request. Not in $(...): a server
# started in a subshell would hold its pipe open.
op_code() { stop_dash; start_dash || return 1; code http://x/api/state > "$T/opc"; }
whoami > "$HOME/fake-operator"
op_code && [ "$(cat "$T/opc")" = 200 ] && ok "this user as the operator: served" || bad "this user as the operator: served" "own operator refused"
echo someone-else > "$HOME/fake-operator"
op_code && [ "$(cat "$T/opc")" = 403 ] && ok "another user as the Tailscale operator: every request refused" || bad "another user as the Tailscale operator: every request refused" "served while another user is the operator"
seen 'refused: another user is the Tailscale operator' "$T/dash.err" && ok "the log says why (the client only gets 403)" || bad "the log says why (the client only gets 403)" "no reason logged"
rm -f "$HOME/fake-operator"; touch "$HOME/fake-tailscale-broken"
op_code && [ "$(cat "$T/opc")" = 403 ] && ok "the setting cannot be read: refused (fail closed)" || bad "the setting cannot be read: refused (fail closed)" "served without reading the operator"
rm -f "$HOME/fake-tailscale-broken"
op_code && [ "$(cat "$T/opc")" = 200 ] && ok "no operator: served" || bad "no operator: served" "no operator refused"
TOK=$(token)
}

case_stale() {
echo "== stale pages, odd bodies, a second claude"
dash_up
tm new-session -d -s trio -c "$W" -- "$ASC_CLAUDE" --session-id 44444444-5555-4666-8777-888888888888
p3=$(claude_in trio) || stop "a claude in trio"
asctl fav "$p3" --name trio >/dev/null; id3=$(jq -r '.entries[] | select(.name == "trio") | .id4' "$HOME/.local/state/agent-session-control/registry.json")
out=$(post '{"action":"off","id":"'"$id3"'","tmux":"old-'"$id3"'"}')
[ "$(tail -1 <<<"$out")" = 400 ] && seen 'out of date' <<<"$out" && tm has-session -t "=trio-$id3" && ok "an action from an out-of-date page (another name): refused, nothing done" || bad "an action from an out-of-date page (another name): refused, nothing done" "a stale page acted: $out"
[ "$(post '{"action":"off","id":"'"$id3"'"}' | tail -1)" = 400 ] && ok "an action without the tmux name: refused" || bad "an action without the tmux name: refused" "an action without the tmux name accepted"
[ "$(post '{"action":"fav","ref":"123","name":[1]}' | tail -1)" = 400 ] && ok "a name that is not a string: 400 (no crash)" || bad "a name that is not a string: 400 (no crash)" "a list as name"
tm new-window -t "=trio-$id3:" -c "$W" -- "$ASC_CLAUDE" --session-id 55555555-6666-4777-8888-999999999999
# shellcheck disable=SC2329  # called by poll
two_claudes() { state | jq -e '.favorites[] | select(.id4 == "'"$id3"'") | .claudes == 2' >/dev/null; }
poll 5 two_claudes && ok "state: two claudes in the favorite's session" || bad "state: two claudes in the favorite's session" "state: claude count wrong"
out=$(post '{"action":"off","id":"'"$id3"'","tmux":"trio-'"$id3"'"}')
[ "$(tail -1 <<<"$out")" = 409 ] && seen 'another claude runs in it' <<<"$out" && ok "off refused: an idle second claude would end too" || bad "off refused: an idle second claude would end too" "off would end a second claude: $out"
post '{"action":"off","id":"'"$id3"'","tmux":"trio-'"$id3"'","force":true}' >/dev/null

tm new-session -d -s quad -c "$W" -- "$ASC_CLAUDE" --session-id 99999999-aaaa-4bbb-8ccc-dddddddddddd
p4=$(claude_in quad) || stop "a claude in quad"
out=$(post '{"action":"fav","ref":"99999999-aaaa-4bbb-8ccc-dddddddddddd","name":"quad"}')
[ "$(tail -1 <<<"$out")" = 200 ] && ok "fav by session id (what the page sends)" || bad "fav by session id (what the page sends)" "fav by session id: $out"
}

case_tmux_hang() {
echo "== a tmux server that does not answer"
dash_up; trio_fav; dev_up
mkdir -p "$HOME/.claude/projects/-hang"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$SID" > "$HOME/.claude/projects/-hang/$SID.jsonl"
srv=$(tm display-message -p '#{pid}')
kill -STOP "$srv"
# asctl gives up on tmux after its own 5 s: 30 s is the test's ceiling, not asctl's
# Each request in a window of its own, the server resumed before each check (a run stopped at a
# check never leaves it stopped).
t0=$(date +%s); r=$(dc -m 30 -o "$T/hung" -w '%{http_code}' http://x/api/state); t1=$(date +%s)
kill -CONT "$srv"
[ "$r" = 200 ] && [ $((t1 - t0)) -lt 25 ] && ok "state still answers while tmux hangs" || bad "state still answers while tmux hangs" "state with a hung tmux: $r after $((t1 - t0)) s"
kill -STOP "$srv"
pj=$(dc -m 30 http://x/api/past)
kill -CONT "$srv"
# not "no server", and no state guessed: what tmux would say is not known
jq -e '.tmux_error == "tmux did not answer: no answer in 5 s" and .server == null and .active == []
	and (.favorites | length > 0 and all(.state == "unknown" and .pid == null))' "$T/hung" >/dev/null \
	&& ok "state while tmux hangs: said, not taken for no server, every favorite unknown" || bad "state while tmux hangs: said, not taken for no server, every favorite unknown" "state: $(jq -c '{tmux_error, server, active, favorites: [.favorites[] | {state, pid}]}' "$T/hung")"
jq -e --arg s "$SID" '[.past[].session_id] | index($s) == null' <<<"$pj" >/dev/null \
	&& ok "past while tmux hangs: a live claude's conversation still not listed" || bad "past while tmux hangs: a live claude's conversation still not listed" "past: $(jq -c '[.past[].session_id]' <<<"$pj")"
jq -e '.tmux_error == "" and .server == true and any(.favorites[]; .state == "on")' <<<"$(state)" >/dev/null \
	&& ok "state once tmux answers again: as before" || bad "state once tmux answers again: as before" "state: $(state | jq -c '{tmux_error, server}')"
pgrep -P "$DPID" -x tmux >/dev/null && bad "no tmux client left waiting" "tmux clients left behind" || ok "no tmux client left waiting"
}

case_transcripts() {
echo "== transcripts and session files that could hang or crash a read"
dash_up; dev_up
mkdir -p "$HOME/.claude/projects/-y"
python3 -c 'import sys; open(sys.argv[1], "w").write("[" * 50000 + "\n")' "$HOME/.claude/projects/-y/66666666-7777-4888-8999-aaaaaaaaaaaa.jsonl"
python3 -c 'import sys; open(sys.argv[1], "w").write("[" * 100000)' "$HOME/.claude/sessions/4000001.json"
mkfifo "$HOME/.claude/projects/-y/77777777-8888-4999-8aaa-bbbbbbbbbbbb.jsonl" "$HOME/.claude/sessions/4000002.json"
ln -s /dev/zero "$HOME/.claude/projects/-y/88888888-9999-4aaa-8bbb-cccccccccccc.jsonl"
[ "$(dc -m 10 -o /dev/null -w '%{http_code}' http://x/api/past)" = 200 ] && ok "past: deep JSON, a FIFO and a symlink to /dev/zero neither hang nor crash it" || bad "past: deep JSON, a FIFO and a symlink to /dev/zero neither hang nor crash it" "past hangs or crashes on odd transcripts"
[ "$(dc -m 10 -o /dev/null -w '%{http_code}' http://x/api/state)" = 200 ] && ok "state: deep JSON and a FIFO in the session files neither hang nor crash it" || bad "state: deep JSON and a FIFO in the session files neither hang nor crash it" "state hangs or crashes on odd session files"
dc http://x/api/past | jq -e '[.past[].session_id] | (index("77777777-8888-4999-8aaa-bbbbbbbbbbbb") == null and index("88888888-9999-4aaa-8bbb-cccccccccccc") == null)' >/dev/null && ok "past: a FIFO or a symlink is not listed" || bad "past: a FIFO or a symlink is not listed" "past lists a FIFO or a symlink"
"$REPO/bin/asctl" fav 66666666-7777-4888-8999-aaaaaaaaaaaa 2>"$T/err" >/dev/null
seen 'is not known' "$T/err" && ! seen Traceback "$T/err" && ok "fav of a deep-JSON transcript: a clean refusal" || bad "fav of a deep-JSON transcript: a clean refusal" "fav of a deep-JSON transcript: $(tail -1 "$T/err")"
state | jq -e '.unknown_files >= 2' >/dev/null && ok "state: they count as session files in an unknown format" || bad "state: they count as session files in an unknown format" "odd session files not counted"
timeout 10 "$REPO/bin/asctl" live >/dev/null && ok "asctl live too" || bad "asctl live too" "asctl live hangs or crashes on them"
rm -f "$HOME/.claude/projects/-y/"* "$HOME/.claude/sessions/4000001.json" "$HOME/.claude/sessions/4000002.json"
}

case_token() {
echo "== the token, a running action at SIGTERM, a socket path too long"
dash_up; trio_fav; trio_off
TOK1=$(token)
[ "$(stat -c %a "$T/run/asctl/token")" = 600 ] && ok "the token file is 0600" || bad "the token file is 0600" "token file mode $(stat -c %a "$T/run/asctl/token")"
stop_dash; start_dash && ok "dash up again, the same token to keep" || bad "dash up again, the same token to keep" "no dash: $(cat "$T/dash.err")"
[ "$(token)" = "$TOK1" ] && ok "the token survives a restart (an open page keeps working)" || bad "the token survives a restart (an open page keeps working)" "a new token after restart"
(post '{"action":"on","id":"'"$id3"'","tmux":"trio-'"$id3"'"}' | tail -1 > "$T/inflight") &
inf=$!
# SIGTERM once the action runs (its tmux session is there; it then waits for claude): a request
# not yet read when the signal comes is refused, rightly, and says nothing about this
# shellcheck disable=SC2329  # called by poll
trio_up() { tm has-session -t "=trio-$id3" 2>/dev/null; }
poll 5 trio_up && ok "the action runs (its tmux session is up) before the SIGTERM" || bad "the action runs (its tmux session is up) before the SIGTERM" "no trio-$id3: $(cat "$T/inflight" 2>&1)"
kill -TERM "$DPID"; wait "$inf"; wait "$DPID" 2>/dev/null; DPID=
[ "$(cat "$T/inflight")" = 200 ] && tm has-session -t "=trio-$id3" && ok "SIGTERM waits for a running action to finish" || bad "SIGTERM waits for a running action to finish" "SIGTERM cut a running action: $(cat "$T/inflight")"
long="$T/run/long/$(printf 'x%.0s' $(seq 1 120)).sock"
timeout 5 "$REPO/bin/asctl" dash --socket "$long" --idle 0 2>"$T/err"; rc=$?
[ "$rc" = 1 ] && seen 'cannot listen' "$T/err" && ok "a socket path too long: a clean error" || bad "a socket path too long: a clean error" "a long socket path: rc $rc, $(tail -1 "$T/err")"
python3 -I -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(30)' "$SOCK" & holder=$!
poll 3 [ -S "$SOCK" ] || stop "the test's own listener on the dashboard's socket"
refuses && seen 'is in use' "$T/err" && ok "a socket another process listens on (asctl-dash.socket) is refused, not removed" || bad "a socket another process listens on (asctl-dash.socket) is refused, not removed" "dash took a socket in use"
[ -S "$SOCK" ] && ok "that socket is still there" || bad "that socket is still there" "that socket was removed"
kill "$holder"; wait "$holder" 2>/dev/null
start_dash && [ "$(code http://x/app.css)" = 200 ] && ok "a socket nothing listens on (stale) is replaced" || bad "a socket nothing listens on (stale) is replaced" "a stale socket blocked the start"
}

case_rc() {
echo "== rc, resurrect and the memory gate from the page"
dash_up; trio_fav
R3='"id":"'"$id3"'","tmux":"trio-'"$id3"'"'
[ "$(post '{"action":"rc","on":true,"title":"Trio work",'"$R3"'}' | tail -1)" = 200 ] && [ "$(jq -r ".entries[\"$id3\"].rc_title" "$REG")" = "Trio work" ] \
	&& state | jq -e --arg i "$id3" '[.favorites[] | select(.id4 == $i)][0].rc_title == "Trio work"' >/dev/null && ok "rc on with a title" || bad "rc on with a title" "rc on from the page failed"
[ "$(post '{"action":"rc","on":"yes",'"$R3"'}' | tail -1)" = 400 ] && ok "rc on must be a boolean" || bad "rc on must be a boolean" "rc took a non-boolean"
python3 -I -c 'import sys, json; sys.path.insert(0, sys.argv[1]); from asc import dash
print(" ".join(dash.action_argv(json.loads(sys.argv[2]))))' "$REPO" '{"action":"rc_renew",'"$R3"'}' | seen -x "rc trio-$id3 renew" \
	&& ok "New claude.ai session from the page: asctl rc NAME-ID renew" || bad "New claude.ai session from the page: asctl rc NAME-ID renew" "rc_renew argv"
[ "$(post '{"action":"rc","on":true,"title":"-x",'"$R3"'}' | tail -1)" = 400 ] && ok "an rc title starting with - refused" || bad "an rc title starting with - refused" "an rc title starting with - accepted"
[ "$(post '{"action":"rc","on":false,'"$R3"'}' | tail -1)" = 200 ] && [ "$(jq -r ".entries[\"$id3\"].rc" "$REG")" = false ] && ok "rc off" || bad "rc off" "rc off failed"
python3 -I -c 'import sys, json; sys.path.insert(0, sys.argv[1]); from asc import dash
for a in sys.argv[2:]: print(" ".join(dash.action_argv(json.loads(a))))' "$REPO" '{"action":"rc","on":true,"next_start":true,'"$R3"'}' '{"action":"rc","on":true,"next_start":false,'"$R3"'}' \
	| paste -sd '|' | seen -x "rc trio-$id3 on --next-start|rc trio-$id3 on" \
	&& [ "$(post '{"action":"rc","on":true,"next_start":"yes",'"$R3"'}' | tail -1)" = 400 ] && [ "$(jq -r ".entries[\"$id3\"].rc" "$REG")" = false ] \
	&& ok "rc with next_start (the page shows it not on): asctl rc --next-start, only the setting; only a boolean" || bad "rc with next_start (the page shows it not on): asctl rc --next-start, only the setting; only a boolean" "next_start argv or check"
[ "$(post '{"action":"resurrect","on":true,'"$R3"'}' | tail -1)" = 200 ] && state | jq -e '.favorites[] | select(.id4 == "'"$id3"'") | .resurrect and .rc' >/dev/null && ok "resurrect on turns rc on" || bad "resurrect on turns rc on" "resurrect on from the page"
[ "$(post '{"action":"note","text":"x",'"$R3"'}' | tail -1)" = 400 ] && ok "no note action from the page" || bad "no note action from the page" "the page can set a note"
post '{"action":"off","force":true,'"$R3"'}' >/dev/null
mem 32000000 1600000
out=$(post '{"action":"on",'"$R3"'}')
[ "$(tail -1 <<<"$out")" = 409 ] && seen '"error": "memory: 5.0% available' <<<"$out" && ok "on refused when memory is short, with the reason" || bad "on refused when memory is short, with the reason" "on with short memory: $out"
state | jq -e '.memory.warn' >/dev/null && ok "state: the memory warning is on below 15%" || bad "state: the memory warning is on below 15%" "no memory warning"
[ "$(post '{"action":"on","force_memory":"yes",'"$R3"'}' | tail -1)" = 409 ] && ok "force_memory only when it is true" || bad "force_memory only when it is true" "force_memory taken from a non-boolean"
[ "$(post '{"action":"on","force_memory":true,'"$R3"'}' | tail -1)" = 200 ] && ok "on with force_memory (after the page's confirm)" || bad "on with force_memory (after the page's confirm)" "forced on failed"
post '{"action":"off","force":true,'"$R3"'}' >/dev/null
mem 32000000 16000000
touch "$HOME/fake-exit-at-once"
out=$(post '{"action":"on",'"$R3"'}')
rm -f "$HOME/fake-exit-at-once"
[ "$(tail -1 <<<"$out")" = 409 ] && seen '"error": "trio-'"$id3"': tmux session started, but claude exited 3 ' <<<"$out" \
	&& ok "on, a claude that ends at once: refused with its exit, not an unknown error" || bad "on, a claude that ends at once: refused with its exit, not an unknown error" "on, claude ending at once: $out"
post '{"action":"off","force":true,'"$R3"'}' >/dev/null
}

case_notices() {
echo "== the page's notices (boot, the watcher, setup), settings, a conversation's length"
dash_up; trio_fav; trio_off
SD="$HOME/.local/state/agent-session-control"
BID=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import memory; print(memory.boot_id())' "$REPO")
bootjs() { printf '{"boot": "%s", "at": 1, "todo": ["%s"], "why": "memory: watched for under 30 s", "done": %s}\n' "$1" "$id3" "$2" > "$SD/boot.json"; }
bootjs "$BID" false
state | jq -e '.boot == null' >/dev/null && ok "boot.lock not held: no boot shown (one that was killed)" || bad "boot.lock not held: no boot shown (one that was killed)" "boot with no lock: $(state | jq -c .boot)"
python3 -I -c 'import fcntl, sys, time; f = open(sys.argv[1], "a"); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(60)' "$SD/boot.lock" & bl=$!
poll_gone 5 flock -n "$SD/boot.lock" true || stop "boot.lock held by the test"
state | jq -e --arg i "$id3" '.boot == {"todo": [$i], "why": "memory: watched for under 30 s"}' >/dev/null \
	&& ok "state: what boot still brings back, and why the next waits (boot.lock held)" || bad "state: what boot still brings back, and why the next waits (boot.lock held)" "boot: $(state | jq -c .boot)"
bootjs "$BID" true
state | jq -e '.boot == null' >/dev/null && ok "boot done: no boot shown" || bad "boot done: no boot shown" "boot done: $(state | jq -c .boot)"
bootjs "not-this-boot" false
state | jq -e '.boot == null' >/dev/null && ok "a boot.json from an earlier boot: none shown" || bad "a boot.json from an earlier boot: none shown" "old boot: $(state | jq -c .boot)"
printf '{"boot": "%s", "todo": "x", "why": 5, "done": false}\n' "$BID" > "$SD/boot.json"
state | jq -e '.boot == null' >/dev/null && ok "an odd boot.json: none shown, no error" || bad "an odd boot.json: none shown, no error" "odd boot.json: $(state | jq -c .boot)"
bootjs "$BID" false; mv "$SD/boot.json" "$T/boot.json"; ln -s "$T/boot.json" "$SD/boot.json"
state | jq -e '.boot == null' >/dev/null && ok "a symlinked boot.json is not read" || bad "a symlinked boot.json is not read" "symlinked boot.json read"
kill "$bl"; wait "$bl" 2>/dev/null
rm -f "$SD/boot.json"
state | jq -e '.watch_at == null' >/dev/null && ok "state: no watcher run yet" || bad "state: no watcher run yet" "watch_at: $(state | jq -c .watch_at)"
echo '{"at": 1700000000, "ended": {}}' > "$SD/watch.json"
state | jq -e '.watch_at == 1700000000' >/dev/null && ok "state: when the watcher last ran" || bad "state: when the watcher last ran" "watch_at: $(state | jq -c .watch_at)"
echo '{"at": "soon"}' > "$SD/watch.json"
state | jq -e '.watch_at == null' >/dev/null && ok "an odd watch.json: no time" || bad "an odd watch.json: no time" "odd watch_at: $(state | jq -c .watch_at)"
rm -f "$SD/watch.json"
state | jq -e '.setup == false' >/dev/null && ok "state: not set up (asctl's units not enabled)" || bad "state: not set up (asctl's units not enabled)" "setup: $(state | jq -c .setup)"
mkdir -p "$HOME/fake-units/enabled"; : > "$HOME/fake-units/asctl-boot.service"; : > "$HOME/fake-units/enabled/asctl-boot.service"
stop_dash; start_dash && state | jq -e '.setup == false' >/dev/null && ok "boot enabled, the watcher not: not set up" || bad "boot enabled, the watcher not: not set up" "half set up: $(state | jq -c .setup)"
: > "$HOME/fake-units/enabled/asctl-watch.timer"
state | jq -e '.setup == false' >/dev/null && ok "setup is asked once a minute, not on every request" || bad "setup is asked once a minute, not on every request" "setup not cached"
stop_dash; start_dash && state | jq -e '.setup == true' >/dev/null && ok "state: set up (boot and the watcher enabled)" || bad "state: set up (boot and the watcher enabled)" "set up: $(state | jq -c .setup)"
mkdir -p "$T/linger"; state | jq -e '.linger == false' >/dev/null && : > "$T/linger/$(id -un)" && state | jq -e '.linger == true' >/dev/null \
	&& ok "state: linger off, then on (its file, read on each request)" || bad "state: linger off, then on (its file, read on each request)" "linger: $(state | jq -c .linger)"
stop_dash; ASC_SYSTEMCTL=/bin/false start_dash && state | jq -e '.setup == null' >/dev/null && ok "no answer from the user manager: setup unknown (no notice)" || bad "no answer from the user manager: setup unknown (no notice)" "no manager: $(state | jq -c .setup)"
stop_dash; start_dash && ok "dash up again, the user manager answering" || bad "dash up again, the user manager answering" "no dash: $(cat "$T/dash.err")"
rm -rf "$HOME/fake-units"
state | jq -e '.settings == {"auto_restart": false, "start_limit": 80}' >/dev/null && ok "state: auto-restart off, start limit 80 by default" || bad "state: auto-restart off, start limit 80 by default" "settings: $(state | jq -c .settings)"
state | jq -e --arg v "$(cat "$REPO/asc/VERSION") (checkout)" '.version == $v' >/dev/null && ok "state: the version this server runs" || bad "state: the version this server runs" "version: $(state | jq -c .version)"
ev1=$(state | jq -r .events_v)
[ "$(post '{"action":"auto_restart","on":true}' | tail -1)" = 200 ] && state | jq -e '.settings.auto_restart' >/dev/null \
	&& [ "$(jq -r '.settings.auto_restart' "$REG")" = true ] && ok "auto-restart on from the page" || bad "auto-restart on from the page" "auto-restart on failed"
tail -1 "$SD/events.jsonl" | jq -e '.kind == "setting" and .by == "page" and .text == "auto-restart on"' >/dev/null \
	&& ok "logged as the page's setting" || bad "logged as the page's setting" "setting event: $(tail -1 "$SD/events.jsonl")"
ev2=$(state | jq -r .events_v)
[ -n "$ev1" ] && [ "$ev1" != "$ev2" ] && [ "$ev2" = "$(state | jq -r .events_v)" ] \
	&& ok "state: the event log's version moves with a new event, not otherwise" || bad "state: the event log's version moves with a new event, not otherwise" "events_v: $ev1 then $ev2"
[ "$(post '{"action":"auto_restart","on":"yes"}' | tail -1)" = 400 ] && ok "auto-restart on must be a boolean" || bad "auto-restart on must be a boolean" "auto-restart took a non-boolean"
[ "$(post '{"action":"auto_restart","on":false}' | tail -1)" = 200 ] && state | jq -e '.settings.auto_restart == false' >/dev/null \
	&& ok "auto-restart off from the page" || bad "auto-restart off from the page" "auto-restart off failed"
# the start limit: each end of the range from the page, logged as the page's; the default not kept
lim_page() { [ "$(post "{\"action\":\"start_limit\",\"pct\":$1}" | tail -1)" = 200 ] && state | jq -e ".settings.start_limit == $1" >/dev/null && [ "$(jq -r .settings.start_limit "$REG")" = "$1" ] \
	&& tail -1 "$SD/events.jsonl" | jq -e --arg t "start limit $1% used" '.kind == "setting" and .by == "page" and .text == $t' >/dev/null; }
lim_page 60 && ok "start limit 60 from the page: saved, in the state, logged as the page's" || bad "start limit 60 from the page: saved, in the state, logged as the page's" "60: $(state | jq -c .settings) / $(tail -1 "$SD/events.jsonl")"
lim_page 85 && ok "start limit 85 from the page: saved, in the state, logged as the page's" || bad "start limit 85 from the page: saved, in the state, logged as the page's" "85: $(state | jq -c .settings) / $(tail -1 "$SD/events.jsonl")"
bodies=('{"action":"start_limit","pct":55}' '{"action":"start_limit","pct":90}' '{"action":"start_limit","pct":62}' '{"action":"start_limit","pct":"70"}'
	'{"action":"start_limit","pct":70.0}' '{"action":"start_limit","pct":70.5}' '{"action":"start_limit","pct":true}' '{"action":"start_limit","pct":null}' '{"action":"start_limit"}')
codes=$(for b in "${bodies[@]}"; do post "$b" | tail -1; echo; done | sort -u | tr '\n' ' ')  # each code on its own line
[ "$codes" = "400 " ] && [ "$(jq -r .settings.start_limit "$REG")" = 85 ] && ok "start limit: 55, 90, 62, a string, 70.0, 70.5, true, null or none: refused (400), nothing changed" \
	|| bad "start limit: 55, 90, 62, a string, 70.0, 70.5, true, null or none: refused (400), nothing changed" "codes: $codes; saved: $(jq -c .settings "$REG")"
post '{"action":"start_limit","pct":80}' | tail -1 | seen -x 200 && jq -e '.settings | has("start_limit") | not' "$REG" >/dev/null && state | jq -e '.settings.start_limit == 80' >/dev/null \
	&& ok "start limit 80 from the page: the default, not kept" || bad "start limit 80 from the page: the default, not kept" "80: $(jq -c .settings "$REG")"
sid3=$(jq -r ".entries[\"$id3\"].session_id" "$REG")
state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .conv_lines == null and .conv_bytes == null' >/dev/null \
	&& ok "state: no length before the watcher counted it" || bad "state: no length before the watcher counted it" "length before a count"
printf '{"%s": {"ino": 7, "size": 1024, "lines": 6, "seen": 2048}}\n' "$sid3" > "$SD/lengths.json"
state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .conv_lines == null' >/dev/null && ok "a first count not done yet: no length shown" || bad "a first count not done yet: no length shown" "partial length shown"
printf '{"%s": {"ino": 7, "size": 2048, "lines": 12, "seen": 2048}, "x": {"ino": 1, "size": 1, "lines": 1, "seen": 1}}\n' "$sid3" > "$SD/lengths.json"
state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .conv_lines == 12 and .conv_bytes == 2048' >/dev/null \
	&& ok "state: a conversation's lines and bytes, as the watcher counted them" || bad "state: a conversation's lines and bytes, as the watcher counted them" "length: $(state | jq -c --arg i "$id3" '.favorites[] | select(.id4 == $i) | [.conv_lines, .conv_bytes]')"
# No length shown for a record with these fields.
oddlen() { printf '{"%s": {"ino": 7, %s}}\n' "$sid3" "$1" > "$SD/lengths.json"
	state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .conv_lines == null' >/dev/null; }
oddlen '"size": 2048, "lines": "12", "seen": 2048' && ok "odd lengths: lines as a string, none shown" || bad "odd lengths: lines as a string, none shown"
oddlen '"size": 2048, "lines": -12, "seen": 2048' && ok "odd lengths: lines below 0, none shown" || bad "odd lengths: lines below 0, none shown"
oddlen '"size": "2048", "lines": 12, "seen": "2048"' && ok "odd lengths: size and seen as strings, none shown" || bad "odd lengths: size and seen as strings, none shown"
rm -f "$SD/lengths.json"
echo "== Claude Code's cleanup: the earliest date, a conversation deleted, a new one from the page"
ttr="$HOME/.claude/projects/-w/$sid3.jsonl"; mkdir -p "${ttr%/*}" "$HOME/.claude"
printf '{"type":"user","cwd":"%s","sessionId":"%s"}\n' "$W" "$sid3" > "$ttr"; touch -d '85 days ago' "$ttr"
echo '{"cleanupPeriodDays": 90}' > "$HOME/.claude/settings.json"
state | jq -e --arg i "$id3" --argjson at "$(( $(stat -c %Y "$ttr") + 90 * 86400 ))" '.keep == {"days": 90, "where": "your settings", "yours": 90, "managed": null} and (.favorites[] | select(.id4 == $i) | .delete_at == $at and .gone == false)' >/dev/null \
	&& ok "state: cleanupPeriodDays and where it is set; a favorite's earliest deletion (its transcript's last write + 90 days)" || bad "state: cleanupPeriodDays and where it is set; a favorite's earliest deletion (its transcript's last write + 90 days)" "state: $(state | jq -c --arg i "$id3" '[.keep, (.favorites[] | select(.id4 == $i) | [.delete_at, .gone])]')"
echo '{"cleanupPeriodDays": 0}' > "$HOME/.claude/settings.json"
state | jq -e --arg i "$id3" '.keep == null and (.favorites[] | select(.id4 == $i) | .delete_at == null)' >/dev/null \
	&& ok "state: a period Claude Code refuses (0): not known, no date" || bad "state: a period Claude Code refuses (0): not known, no date" "state: $(state | jq -c '.keep')"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d: d["entries"][sys.argv[2]]["transcript_seen"] = d["entries"][sys.argv[2]]["session_id"]' "$REPO" "$id3"
rm -f "$ttr"
state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .gone == true and .delete_at == null' >/dev/null \
	&& ok "state: its conversation deleted (seen, its transcript gone)" || bad "state: its conversation deleted (seen, its transcript gone)" "state: $(state | jq -c --arg i "$id3" '.favorites[] | select(.id4 == $i) | [.gone, .delete_at]')"
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import dash
for n in (True, "yes", None):
    print(" ".join(dash.action_argv({"action": "on", "id": sys.argv[2], "tmux": "trio-" + sys.argv[2], "new": n})))' "$REPO" "$id3" \
	| tr '\n' '|' | seen -xF "on trio-$id3 --new|on trio-$id3|on trio-$id3|" && ok "on from the page: --new only when it asks (new: true)" || bad "on from the page: --new only when it asks (new: true)" "argv not as expected"
out=$(post '{"action":"on","new":true,"id":"'"$id3"'","tmux":"trio-'"$id3"'"}')
[ "$(tail -1 <<<"$out")" = 200 ] && claude_in "trio-$id3" >/dev/null && state | jq -e --arg i "$id3" '.favorites[] | select(.id4 == $i) | .gone == false' >/dev/null \
	&& ok "Start a new conversation from the page: on, no longer deleted" || bad "Start a new conversation from the page: on, no longer deleted" "page --new: $out"
echo "== Keep conversations: Claude Code's cleanupPeriodDays from the page (asctl retention)"
CS="$HOME/.claude/settings.json"; mkdir -p "$ASC_CLAUDE_MANAGED"; echo '{"cleanupPeriodDays": 90}' > "$CS"; echo '{"cleanupPeriodDays": 365}' > "$ASC_CLAUDE_MANAGED/managed-settings.json"
state | jq -e '.keep == {"days": 365, "where": "managed settings", "yours": 90, "managed": 365}' >/dev/null && k1=ok || k1=$(state | jq -c .keep)
rm -f "$ASC_CLAUDE_MANAGED/managed-settings.json"; echo '{}' > "$CS"
[ "$k1" = ok ] && state | jq -e '.keep == {"days": 30, "where": "the default", "yours": null, "managed": null}' >/dev/null \
	&& ok "state: keep: the period that applies, where from, yours and the managed settings' own (null: not set)" || bad "state: keep: the period that applies, where from, yours and the managed settings' own (null: not set)" "$k1 / $(state | jq -c .keep)"
python3 -I - "$REPO" <<'PY' | tr '\n' '|' | seen -xF "retention 90|retention default|retention 1 --dry-run|retention 36500 --yes|retention 30|refused|refused|refused|refused|refused|refused|refused|refused|" \
	&& ok "retention from the page: days 1 to 36500 or \"default\", --dry-run and --yes only when true; 0, 36501, a string, true, 9.5, null or none: refused" || bad "retention from the page: days 1 to 36500 or \"default\", --dry-run and --yes only when true; 0, 36501, a string, true, 9.5, null or none: refused" "argv not as expected"
import sys; sys.path.insert(0, sys.argv[1]); from asc import dash
for a in ({"days": 90}, {"days": "default"}, {"days": 1, "dry_run": True}, {"days": 36500, "yes": True}, {"days": 30, "yes": "yes", "dry_run": 1},
          {"days": 0}, {"days": 36501}, {"days": "30"}, {"days": True}, {"days": 9.5}, {"days": None}, {}, {"days": "Default"}):
    try:
        print(" ".join(dash.action_argv(dict(a, action="retention", id="retention"))))
    except dash.RegistryError:
        print("refused")
PY
echo '{"theme": "dark", "cleanupPeriodDays": 90}' > "$CS"
o1=$(post '{"action":"retention","id":"retention","days":180}'); v1=$(jq .cleanupPeriodDays "$CS")
o2=$(post '{"action":"retention","id":"retention","days":30}'); v2=$(jq .cleanupPeriodDays "$CS")
o3=$(post '{"action":"retention","id":"retention","days":30,"dry_run":true}'); v3=$(jq .cleanupPeriodDays "$CS")
o4=$(post '{"action":"retention","id":"retention","days":30,"yes":true}'); v4=$(jq -c . "$CS")
[ "$(tail -1 <<<"$o1")" = 200 ] && [ "$v1" = 180 ] && [ "$(tail -1 <<<"$o2")" = 409 ] && head -1 <<<"$o2" | jq -e '.ok == false and (.error | test("^(Claude Code.s next cleanup .about once a day. deletes [0-9]+ conversations?|No conversation is older than 30 days now).* Nothing changed: asctl retention 30 --yes sets it$"))' >/dev/null && [ "$v2" = 180 ] \
	&& [ "$(tail -1 <<<"$o3")" = 200 ] && head -1 <<<"$o3" | jq -e '.ok and (.out | test("^(Claude Code.s next cleanup|No conversation is older than 30 days now)"))' >/dev/null && [ "$v3" = 180 ] \
	&& [ "$(tail -1 <<<"$o4")" = 200 ] && [ "$v4" = '{"theme":"dark","cleanupPeriodDays":30}' ] && state | jq -e '.keep.yours == 30' >/dev/null \
	&& ok "retention from the page: raising sets it; lowering without yes refused (409, saying what goes); dry_run says it, writes nothing; yes sets it" || bad "retention from the page: raising sets it; lowering without yes refused (409, saying what goes); dry_run says it, writes nothing; yes sets it" "$o1 / $o2 / $o3 / $o4 / $v4"
echo "== a favorite's launcher on the page: shown, never set"
mkdir -p "$HOME/lbin"; printf '#!/bin/sh\nexec claude "$@"\n' > "$HOME/lbin/run"; chmod 700 "$HOME/lbin/run"
lset() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from asc import registry
with registry.changing() as d:
    e = d["entries"][sys.argv[2]]
    e.pop("launcher", None) if sys.argv[3] == "-" else e.update(launcher=sys.argv[3])' "$REPO" "$id3" "$1"; }
lof() { state | jq -c --arg i "$id3" '.favorites[] | select(.id4 == $i) | [.launcher, .launcher_why]'; }
lset "$HOME/lbin/run"; l1=$(lof); chmod o+w "$HOME/lbin/run"; l2=$(lof); lset -; l3=$(lof)
[ "$l1" = "[\"$HOME/lbin/run\",\"\"]" ] && [ "$l2" = "[\"$HOME/lbin/run\",\"others can write to it\"]" ] && [ "$l3" = '[null,""]' ] \
	&& ok "state: launcher: its path, and why it can't be used now (\"\": it can; null: none)" || bad "state: launcher: its path, and why it can't be used now (\"\": it can; null: none)" "$l1 / $l2 / $l3"
o=$(post '{"action":"launcher","id":"'"$id3"'","path":"/bin/sh"}')
[ "$(tail -1 <<<"$o")" != 200 ] && [ "$(lof)" = '[null,""]' ] && ok "the page cannot set a launcher (no such action)" || bad "the page cannot set a launcher (no such action)" "$o / $(lof)"
rm -rf "$HOME/lbin"
trio_off; rm -f "$HOME/.claude/settings.json"
}

case_prefix() {
echo "== prefix and idle exit"
fresh; dash_conf; tmux_up; icon_cached
stop_dash
printf '{"login": "%s", "host": "%s", "prefix": "/u"}\n' "$LOGIN" "$HOST" > "$CONF"
PREFIX=/u
start_dash && [ "$(stat -c %a "$T/run/asctl")" = 700 ] && ok "the socket folder is still 0700 after a restart" || bad "the socket folder is still 0700 after a restart" "socket folder mode changed"
[ "$(code http://x/u/api/state)" = 200 ] && ok "under the prefix: 200" || bad "under the prefix: 200" "prefix: $(code http://x/u/api/state)"
[ "$(code http://x/api/state)" = 404 ] && [ "$(code http://x/x/api/state)" = 404 ] && ok "outside the prefix: 404 (also a path as long as it)" || bad "outside the prefix: 404 (also a path as long as it)" "outside the prefix served"
[ "$(code http://x/u)" = 301 ] && dc -D - -o /dev/null http://x/u | seen -i '^location: /u/' && ok "the prefix without a slash redirects to /u/" || bad "the prefix without a slash redirects to /u/" "no redirect for /u"
TOK=$(token); [ ${#TOK} -ge 40 ] && ok "the page under the prefix" || bad "the page under the prefix" "no page under the prefix"
printf 'not a png' > "$ic"
[ "$(anon http://x/u/icon-maskable-512.png | head -c 4 | od -An -tx1 | tr -d ' ')" = 89504e47 ] && ok "a cached file that is no PNG is drawn again" || bad "a cached file that is no PNG is drawn again" "a broken cache file served"
[ "$(acode http://x/u/manifest.json)" = 200 ] && [ "$(acode http://x/u/icon-192.png)" = 200 ] && ok "the app files under the prefix, without a login" || bad "the app files under the prefix, without a login" "app files under the prefix"
[ "$(acode http://x/manifest.json)" = 403 ] && ok "and not outside it" || bad "and not outside it" "the manifest served outside the prefix"
stop_dash
[ -e "$SOCK" ] && bad "SIGTERM: the server removes its socket" "SIGTERM left the socket file" || ok "SIGTERM: the server removes its socket"
start_dash 2 && ok "dash up, idle exit after 2 s: before the refused requests" || bad "dash up, idle exit after 2 s: before the refused requests" "no dash: $(cat "$T/dash.err")"
for _ in 1 2 3 4 5 6 7; do curl -s -o /dev/null --unix-socket "$SOCK" -H "Host: $HOST" "http://x/u/"; sleep 0.5; done
kill -0 "$DPID" 2>/dev/null && bad "refused requests do not keep dash alive" "refused requests kept dash from its idle exit" || ok "refused requests do not keep dash alive"
DPID=
start_dash 2 && ok "dash up, idle exit after 2 s: before it is left idle" || bad "dash up, idle exit after 2 s: before it is left idle" "no dash: $(cat "$T/dash.err")"
sleep 3.5
kill -0 "$DPID" 2>/dev/null && bad "dash exits when idle" "dash still runs after 2 s idle" || ok "dash exits when idle"
[ -e "$SOCK" ] && bad "it removes its socket on exit" "the socket file was left behind" || ok "it removes its socket on exit"
DPID=
}

case_systemd() {
echo "== systemd socket activation"
fresh; dash_conf /u; tmux_up
if command -v systemd-socket-activate >/dev/null; then
	mkdir -p "$T/sa"; chmod 700 "$T/sa"
	systemd-socket-activate -E HOME -E PATH -E ASC_TMUX_SOCKET ${ASC_MUT_RUN:+-E ASC_MUT_RUN} -l "$T/sa/s.sock" "$REPO/bin/asctl" dash --idle 0 2>"$T/err" & DPID=$!
	poll 3 [ -S "$T/sa/s.sock" ] || stop "systemd-socket-activate listening"
	chmod 666 "$T/sa/s.sock"  # before the first connection, which starts asctl
	curl -s -m 5 -o /dev/null --unix-socket "$T/sa/s.sock" http://x/ ; sleep 0.5
	seen 'open to other users' "$T/err" && ok "a passed socket open to other users is refused" || bad "a passed socket open to other users is refused" "a passed socket 0666 accepted: $(tail -1 "$T/err")"
	stop_dash; rm -f "$T/sa/s.sock"
	systemd-socket-activate -E HOME -E PATH -E ASC_TMUX_SOCKET ${ASC_MUT_RUN:+-E ASC_MUT_RUN} -l "$T/sa/s.sock" "$REPO/bin/asctl" dash --idle 0 2>"$T/sa.err" & DPID=$!
	poll 3 [ -S "$T/sa/s.sock" ] || stop "systemd-socket-activate listening again"
	r=$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$T/sa/s.sock" -H "Tailscale-User-Login: $LOGIN" -H "Host: localhost" -H "$XFH" -H "$XFF" http://x/u/api/state)
	[ "$r" = 200 ] && ok "serves on the socket systemd passes" || bad "serves on the socket systemd passes" "socket activation: $r $(tail -2 "$T/sa.err")"
	stop_dash
else
	skip "a passed socket open to other users is refused" "systemd-socket-activate not installed"
	skip "serves on the socket systemd passes" "systemd-socket-activate not installed"
fi
}

# A machine install's releases as install.sh lays them out, $R/releases/<12 hex> (copies of this
# checkout's asc/ and bin/) and current pointing at one, served from systemd's socket the way
# asctl-dash.socket does it (tests/dash/sockact.py: it starts the server again at the next
# request once it exits).
# The releases as install.sh lays them out, current at release A, served from systemd's socket by
# tests/dash/sockact.py, and the helpers both release cases use (ver, starts, point). The
# server's pid in DPID.
release_up() {
R="$T/opt" A=aaaaaaaaaaaa B=bbbbbbbbbbbb
mkdir -p "$R/releases/$A" "$R/releases/$B" "$R/releases/dddddddddddd" "$R/releases/stage-x/bin" "$T/elsewhere/releases/cccccccccccc/bin"
cp -R "$REPO/asc" "$REPO/bin" "$R/releases/$A/"; cp -R "$REPO/asc" "$REPO/bin" "$R/releases/$B/"
cp "$REPO/bin/asctl" "$R/releases/stage-x/bin/"; cp "$REPO/bin/asctl" "$T/elsewhere/releases/cccccccccccc/bin/"
V=$(cat "$REPO/asc/VERSION"); echo 9.9.9 > "$R/releases/$B/asc/VERSION"
# current switched as install.sh switches it: a new link renamed over the old one
point() { ln -sfn "$1" "$R/current.new" && mv -T "$R/current.new" "$R/current"; }
point "releases/$A"
mkdir -p "$T/sa"; chmod 700 "$T/sa"
SOCK="$T/sa/s.sock"
python3 -I "$REPO/tests/dash/sockact.py" "$SOCK" "$T/sa.log" "$R/current/bin/asctl" dash --idle 0 2>"$T/sa.err" & DPID=$!
poll 3 [ -S "$SOCK" ] || stop "the test's socket activation listening"
ver() { dc -m 5 "http://x/u/api/state" | jq -r '.version // empty' 2>/dev/null; }
starts() { grep -c '^start' "$T/sa.log"; }
}

case_release() {
echo "== a new release: the server follows it (from systemd's socket only)"
fresh; dash_conf /u; tmux_up
release_up
[ "$(ver)" = "$V (release $A)" ] && ok "release: on systemd's socket it runs the release current points at" || bad "release: on systemd's socket it runs the release current points at" "version $(ver): $(tail -3 "$T/sa.err")"
# Each server looks once a second; one that exits takes up to 0.5 s more to stop taking requests
stays() { sleep 2.5; ! seen 'installed: exiting' "$T/sa.err" && [ "$(starts)" = 1 ] && [ "$(ver)" = "$V (release $A)" ]; }
# before the page: a server that took the unchanged current for a new release exits at its first
# look, and page_get (a setup step) could land in that exit and stop the case before this check
stays && ok "release: current unchanged: the same server" || bad "release: current unchanged: the same server" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
page_get
seen "name=\"asctl-version\" content=\"$V (release $A)\"" "$T/page" && ok "release: the page carries the version of the server that sent it" || bad "release: the page carries the version of the server that sent it" "$(grep -o 'name="asctl-version"[^>]*' "$T/page")"
point "$T/elsewhere/releases/cccccccccccc"
stays && ok "release: current at a release in another releases/ folder: it stays" || bad "release: current at a release in another releases/ folder: it stays" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
point releases/stage-x
stays && ok "release: current at a folder in releases/ not named as a release: it stays" || bad "release: current at a folder in releases/ not named as a release: it stays" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
point releases/dddddddddddd
stays && ok "release: current at a release folder without bin/asctl: it stays" || bad "release: current at a release folder without bin/asctl: it stays" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
rm "$R/current"
stays && ok "release: no current link: it stays" || bad "release: no current link: it stays" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
# shellcheck disable=SC2046  # pids
kill $(pgrep -P "$DPID") "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=
SOCK="$T/run/asctl/dash.sock"
}

# The release case after its "it stays" checks (split off case release, whose waits of 2.5 s
# each they would otherwise run after): a held action, a slow page load, then the switch.
case_release_after() {
echo "== a new release: an action and a page load in flight, then the switch"
fresh; dash_conf /u; tmux_up
release_up
point "releases/$A"
TOK=$(token)
# What release A's server runs for an action from now on (bin/asctl of its own release): a stub
# that runs until the test says. It is not asctl: what is tested is the server waiting for it.
printf '#!/bin/sh\n: > "%s/act-running"\ni=0\nwhile [ ! -e "%s/act-go" ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i + 1)); done\necho held\n' "$T" "$T" > "$R/releases/$A/bin/asctl.new"
chmod 755 "$R/releases/$A/bin/asctl.new"; mv "$R/releases/$A/bin/asctl.new" "$R/releases/$A/bin/asctl"
(post '{"action":"auto_restart","id":"auto_restart","on":true}' | tail -1 > "$T/act-out") & act=$!
poll 5 [ -e "$T/act-running" ] || stop "the test's held action running"
# A page load the server takes before it exits: its first line now, the rest once told
python3 -I -c 'import json, os, socket, sys, time
s = socket.socket(socket.AF_UNIX); s.settimeout(20); s.connect(sys.argv[1])
s.sendall(b"GET /u/api/state HTTP/1.1\r\n")
open(sys.argv[2], "w").close()
while not os.path.exists(sys.argv[3]):
    time.sleep(0.05)
data = b""
try:
    s.sendall(("Host: localhost\r\nTailscale-User-Login: %s\r\nX-Forwarded-Host: %s\r\nX-Forwarded-For: 192.0.2.10\r\n"
               "Connection: close\r\n\r\n" % (sys.argv[4], sys.argv[5])).encode())
    while True:
        b = s.recv(65536)
        if not b:
            break
        data += b
except OSError:
    pass
head, _, body = data.partition(b"\r\n\r\n")
try:
    v = json.loads(body).get("version")
except ValueError:
    v = None
print(head.split()[1].decode() if len(head.split()) > 1 else "none", v)' "$SOCK" "$T/slow-ready" "$T/slow-go" "$LOGIN" "$HOST" > "$T/slow-out" & slow=$!
poll 5 [ -e "$T/slow-ready" ] || stop "the test's slow page load sent its first line"
sleep 0.3
point "releases/$B"
sleep 2.5
[ "$(ver)" = "$V (release $A)" ] && ! seen 'installed: exiting' "$T/sa.err" && ok "release: while an action runs, the old server still answers" || bad "release: while an action runs, the old server still answers" "version $(ver): $(tail -2 "$T/sa.err")"
: > "$T/act-go"; wait "$act"
[ "$(cat "$T/act-out")" = 200 ] && ok "release: the running action ends as it would (200)" || bad "release: the running action ends as it would (200)" "action: $(cat "$T/act-out")"
poll 5 seen "release $B installed: exiting" "$T/sa.err" && ok "release: then the server exits, naming the release" || bad "release: then the server exits, naming the release" "$(tail -2 "$T/sa.err")"
sleep 1
: > "$T/slow-go"; wait "$slow"
[ "$(cat "$T/slow-out")" = "200 $V (release $A)" ] && ok "release: a page load it took before it exits is answered, by it" || bad "release: a page load it took before it exits is answered, by it" "$(cat "$T/slow-out")"
[ "$(ver)" = "9.9.9 (release $B)" ] && [ "$(starts)" = 2 ] && ok "release: the next request starts it again, from the new release" || bad "release: the next request starts it again, from the new release" "starts $(starts), version $(ver): $(tail -2 "$T/sa.err")"
# shellcheck disable=SC2046  # pids
kill $(pgrep -P "$DPID") "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=
cp "$REPO/bin/asctl" "$R/releases/$A/bin/asctl"; point "releases/$A"
SOCK="$T/run/asctl/dash.sock"
"$R/releases/$A/bin/asctl" dash --idle 600 2>"$T/dash.err" & DPID=$!  # as the unit runs it
# shellcheck disable=SC2329  # called by poll
up() { [ "$(code "http://x/u/app.css")" != 000 ]; }
poll 5 up || stop "release A's dashboard on its own socket"
point "releases/$B"
sleep 2.5
kill -0 "$DPID" 2>/dev/null && [ "$(ver)" = "$V (release $A)" ] && ok "release: without systemd's socket it keeps its release (nothing would start it again)" || bad "release: without systemd's socket it keeps its release (nothing would start it again)" "version $(ver): $(tail -2 "$T/dash.err")"
stop_dash
# A checkout on systemd's socket, in releases/checkout with a current link beside releases/ that
# points at a whole release next to it: only a release's name is missing
mkdir -p "$T/co/releases/checkout" "$T/co/releases/eeeeeeeeeeee/bin"
cp -R "$REPO/asc" "$REPO/bin" "$T/co/releases/checkout/"; cp "$REPO/bin/asctl" "$T/co/releases/eeeeeeeeeeee/bin/"
ln -s releases/eeeeeeeeeeee "$T/co/current"
SOCK="$T/sa/s.sock"; rm -f "$SOCK"
python3 -I "$REPO/tests/dash/sockact.py" "$SOCK" "$T/sa2.log" "$T/co/releases/checkout/bin/asctl" dash --idle 0 2>"$T/sa2.err" & DPID=$!
poll 3 [ -S "$SOCK" ] || stop "the test's socket activation listening, for a checkout"
first=$(ver); sleep 2.5
[ "$first" = "$V (checkout)" ] && ! seen 'installed: exiting' "$T/sa2.err" && [ "$(ver)" = "$V (checkout)" ] && [ "$(grep -c '^start' "$T/sa2.log")" = 1 ] && ok "release: a checkout never follows one, even on systemd's socket" || bad "release: a checkout never follows one, even on systemd's socket" "version $first, then $(ver): $(tail -2 "$T/sa2.err")"
# shellcheck disable=SC2046  # pids
kill $(pgrep -P "$DPID") "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=
SOCK="$T/run/asctl/dash.sock"
}

run_cases dash page config socket pwa name state actions_token actions_fav actions_restart actions_new past client operator stale tmux_hang transcripts token rc notices prefix systemd release release_after

echo "dash: $pass passed, $fail failed"
[ "$fail" = 0 ]
