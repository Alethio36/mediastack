#!/usr/bin/env bash
# lib/common.sh — shared base for mediastack.sh and its libraries: terminal
# colours, output primitives, and .env access. Sourced first by the entrypoint
# (after SCRIPT_DIR and ENV_FILE are set); not executed directly.

# ---------------------------------------------------------------- output --
# shellcheck disable=SC2034  # colour vars are consumed by callers in the entrypoint and other libs
if [[ -t 1 ]]; then
    C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YLW=$'\e[33m'; C_BLU=$'\e[34m'
    C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
    C_RED=""; C_GRN=""; C_YLW=""; C_BLU=""; C_BLD=""; C_RST=""
fi
# A secret an app put in its own message — a URL's ?apikey=... in an arr's
# error, relayed as it came — never reaches the screen, a run's record (local/
# runs/) or a notification: an indexer re-test printed Prowlarr's API key (the
# test box, Dec 2026). The value goes, the name stays (what failed still reads).
# Only when one is there does sed run: the line is passed in M, no subshell.
SECRET_PARAM_RE='[?&](apikey|api_key|apiKey|access_token|token|password|passkey|key)='
_mask() { M=$*; [[ "$M" =~ $SECRET_PARAM_RE ]] || return 0; M=$(sed -E 's/([?&](apikey|api_key|apiKey|access_token|token|password|passkey|key)=)[^]&[:space:]"'"'"']+/\1***/g' <<<"$M"); }
# while doctor runs, each line also goes into its record (doctor_rec, lib/doctor.sh):
# no check reaches the screen without reaching the record
info()  { local M; _mask "$*"; echo "${C_BLU}::${C_RST} $M"; [[ -z "${DOCTOR_REC:-}" ]] || doctor_rec info "$M"; }
ok()    { local M; _mask "$*"; echo "${C_GRN}OK${C_RST} $M"; [[ -z "${DOCTOR_REC:-}" ]] || doctor_rec ok "$M"; }
warn()  { local M; _mask "$*"; echo "${C_YLW}WARN${C_RST} $M"; [[ -z "${DOCTOR_REC:-}" ]] || doctor_rec warn "$M"; }
fail()  { local M; _mask "$*"; echo "${C_RED}FAIL${C_RST} $M"; [[ -z "${DOCTOR_REC:-}" ]] || doctor_rec fail "$M"; }
die()   { local M; _mask "$*"; echo "${C_RED}ERROR${C_RST} $M" >&2; exit 1; }
hr()    { # a section's header; a wire turn's carries where the run is (WIRE_TURN_TAG: "3 of 17")
    local t="$*"; [[ -z "${WIRE_TURN_TAG:-}" || "$t" != "wire: "* ]] || t+=" ($WIRE_TURN_TAG)"
    echo "── $t ────────────────────────────────────────────"; [[ -z "${DOCTOR_REC:-}" || "$*" != "doctor: "* ]] || DOCTOR_SECTION=${*#doctor: }
}

# The entrypoint's ERR trap (set -E carries it into functions). An unguarded
# command that fails ends the run under set -e; this names it in one line.
# BASH_COMMAND is the command's text before expansion, so no secret value is
# printed. Only the main shell reports — that is where a failure ends the
# run: a failing $( ), ( ) or pipeline part is named once, by the line in
# the main shell that it fails, and a process substitution's failure, whose
# status nothing reads, is not named at all. Silent wherever the failure is
# handled (bash skips the trap under if/while/!/&&/||). The exit code is
# untouched; exit (and so die) never fires the trap.
on_err() {
    local rc=$? cmd=${BASH_COMMAND//$'\n'/ } src chain="" i
    [[ $- == *e* ]] && (( BASH_SUBSHELL == 0 )) || return 0
    src=${BASH_SOURCE[1]:-$0}; src=${src#"$SCRIPT_DIR"/}; src=${src#./}   # no [1] at a bash -c top level
    # FUNCNAME[0] is on_err; bash's own "main" for a script's top level is the
    # entry called from line 0 (absent under bash -c, where the tests run)
    for (( i = 1; i < ${#FUNCNAME[@]}; i++ )); do
        (( BASH_LINENO[i] == 0 )) || chain+="${chain:+ < }${FUNCNAME[i]}"
    done
    echo "${C_RED}ERROR${C_RST} unhandled failure (exit $rc) at $src:${BASH_LINENO[0]}${chain:+ in $chain}: $cmd" >&2
}

# What runs at exit, in the main shell: one EXIT trap, armed by the first
# hook, runs every hook, newest first, each given the run's exit status. A
# second `trap … EXIT` would silently replace the others — the run record's
# footer among them — so code adds a hook here instead.
EXIT_HOOKS=()
on_exit() { EXIT_HOOKS+=("$1"); trap run_exit_hooks EXIT; }   # on_exit FUNCTION — call FUNCTION RC when the run ends
run_exit_hooks() {
    local rc=$? i
    for (( i = ${#EXIT_HOOKS[@]} - 1; i >= 0; i-- )); do "${EXIT_HOOKS[i]}" "$rc" || true; done
}

# sudo forgets the password after a gap with no sudo call (15 min on Debian),
# and one long step (a first image pull) is such a gap. A background loop
# renews it while this run lives. -n: it never asks, so it only keeps a
# password already typed in this run's terminal. Root (the panel, the
# timers) needs none; without a terminal there is no terminal's ticket.
SUDO_KEEPALIVE_EVERY=60   # seconds
sudo_keepalive() {
    (( $(id -u) == 0 )) && return 0
    [[ -t 0 ]] || return 0
    local parent=$$
    # 8<&- 9<&-: a lock this run already holds (upgrade hands the maintenance
    # lock across its exec; audit's is fd 9) must not be inherited — killed at
    # exit, the loop leaves its `sleep` behind, and that would hold the lock
    # for up to a minute after the run (found live, Nov 2026: `up` refused)
    (
        trap - ERR; set +e   # a renewal before the first sudo fails, quietly
        run_fds_close        # nor the run record's pipe, which would hold its footer back until the last sleep ends
        while kill -0 "$parent" 2>/dev/null; do
            sudo -n -v
            sleep "$SUDO_KEEPALIVE_EVERY"
        done
    ) </dev/null >/dev/null 2>&1 8<&- 9<&- &
    SUDO_KEEPALIVE_PID=$!
    on_exit sudo_keepalive_stop
}
sudo_keepalive_stop() { kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true; }

# configure's check pass (lib/answers.sh) asks nothing: a question reached
# there lacks its guard, and asking would hang an unattended run
prompt_guard() {
    [[ "${ANSWERS_PASS:-}" != check ]] || die "configure's check reached the question '$1' — it has no answers-file guard (a bug)"
    # enable without a terminal (questionnaire --for): this question needs an answer nobody can give
    (( ! ${Q_NO_TERMINAL:-0} )) || { echo "${C_RED}ERROR${C_RST} '$1' needs an answer, and there is no terminal to ask on — run this in a terminal" >&2; exit 3; }
}

confirm_yes() { # confirm_yes "question" -> 0 yes (also Enter, or input that has ended) / 1 no
    prompt_guard "$1"
    local ans
    read -r -p "$1 [Y/n]: " ans || true
    [[ -z "$ans" || "${ans,,}" == y || "${ans,,}" == yes ]]
}

hidden_clean() { # hidden_clean VALUE -> HIDDEN_VAL: without terminal escape sequences or control characters (says so when it took any)
    # an arrow key pressed while pasting into a hidden prompt arrives as ESC [ B,
    # unseen — it glued ^[[B onto a webhook URL (found live, Oct 2026)
    local c
    c=$(printf '%s' "$1" | sed -E $'s/\x1b\\[[0-9;?]*[ -/]*[@-~]//g; s/\x1bO[A-Za-z]//g; s/[[:cntrl:]]//g')
    if [[ "$c" != "$1" ]]; then warn "took $(( ${#1} - ${#c} )) terminal control character(s) out of what you pasted (an arrow key?)"; fi
    HIDDEN_VAL=$c
}

ask_hidden() { # ask_hidden "prompt" -> REPLY_VAL, typed without echo; empty is an answer
    prompt_guard "$1"
    local a
    read -r -s -p "$1: " a || [[ -n "$a" ]] || { echo; die "no answer to '$1': the input ended"; }
    echo; hidden_clean "$a"; REPLY_VAL=$HIDDEN_VAL
}

table_print() { # TSV on stdin, its first line the heading -> columns aligned, two spaces apart
    awk -F'\t' '{ for (i = 1; i <= NF; i++) { c[NR, i] = $i; if (length($i) > w[i]) w[i] = length($i) } n = NR; if (NF > f) f = NF }
        END { for (r = 1; r <= n; r++) { line = ""; for (i = 1; i <= f; i++) line = line sprintf(i < f ? "%-" w[i] + 2 "s" : "%s", c[r, i]); print line } }'
}

confirm() { # confirm "question" -> 0 yes / 1 no
    prompt_guard "$1"
    local ans
    read -r -p "$1 [y/N]: " ans
    [[ "${ans,,}" == y || "${ans,,}" == yes ]]
}

ts_age_hours() { # ts_age_hours YYYYMMDD-HHMMSS[...] -> whole hours since then; rc 1 if unparseable
    local t
    [[ "$1" =~ ^([0-9]{8})-([0-9]{2})([0-9]{2})([0-9]{2}) ]] || return 1
    t=$(date -d "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}:${BASH_REMATCH[3]}:${BASH_REMATCH[4]}" +%s 2>/dev/null) || return 1
    echo $(( ( $(date +%s) - t ) / 3600 ))
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed. Run: ./mediastack.sh install"; }

# jq 1.6's -e exits 0 on empty input (1.7 exits 4): every `… | jq -e` check of
# an app that answered nothing would pass — LazyLibrarian down read as its new
# key taken (found running CI on 1.6, 29 Nov 2026). Debian 13 and Ubuntu 24.04
# ship 1.7.1; Debian 12 and Ubuntu 22.04 ship 1.6 and are not supported.
JQ_MIN=1.7
jq_unsupported() { # [VERSION] -> why this jq cannot run the stack; nothing when it can
    local v=${1:-}
    [[ -n "$v" ]] || v=$(jq --version 2>/dev/null) || { echo "jq is not installed"; return 0; }
    v=${v#jq-}
    [[ "$(printf '%s\n%s\n' "$v" "$JQ_MIN" | sort -V | sed -n 1p)" == "$JQ_MIN" ]] \
        || echo "jq $v is older than $JQ_MIN: it reads an app's empty answer as success, so checks that must fail would pass"
}
JQ_FLOOR_HINT="mediastack runs on Debian 13+ or Ubuntu 24.04+ (their jq is 1.7.1)"

SYSTEMD_DIR=/etc/systemd/system   # every mediastack unit is SYSTEMD_DIR/mediastack-* (lib/footprint.sh)

# ------------------------------------------------------------- env layer --
# Every root a deployment has, in .env: where each kind of state lives.
# shellcheck disable=SC2034  # read by the entrypoint and lib/doctor.sh
ROOTS=(CONFIG_ROOT DATA_ROOT CACHE_ROOT TRANSCODE_ROOT BACKUP_ROOT)
dir_ensure() { # dir_ensure DIR MODE [OWNER] [GROUP] — the folder (parents too) with this mode, owner and group (left as they are when not given); touched only when one differs
    local d=$1 mode=$2 u=${3:-} g=${4:-} have hu hg hm
    [[ -z "$g" || "$g" =~ ^[0-9]+$ ]] || { g=$(getent group "$g" | cut -d: -f3) && [[ -n "$g" ]] || die "dir_ensure: no group '$4' on this host"; }
    if have=$(sudo stat -c '%u %g %a' "$d" 2>/dev/null); then
        read -r hu hg hm <<<"$have"
        # a settled run writes nothing (scripts/settled-live.sh): install -d on every run re-applied the same owner and mode (Dec 2026)
        [[ ( -z "$u" || "$u" == "$hu" ) && ( -z "$g" || "$g" == "$hg" ) ]] && (( 8#$hm == 8#$mode )) && return 0
    fi
    local opts=(-m "$mode"); [[ -z "$u" ]] || opts+=(-o "$u"); [[ -z "$g" ]] || opts+=(-g "$g")
    sudo install -d "${opts[@]}" "$d"
}

# Every apt run of mediastack's waits for the host's own (unattended-upgrades,
# daily at a time of its choosing) to let go of the package lock, rather than
# failing at once: one held it as nuke ran, and nuke stopped half done (the
# matrix, 16 Dec 2026). CI holds every apt call here (scripts/test-footprint.sh).
APT_LOCK_WAIT=600
host_apt() { sudo apt-get -o "DPkg::Lock::Timeout=$APT_LOCK_WAIT" "$@"; }   # host_apt ARGS... — apt-get as root, waiting up to APT_LOCK_WAIT seconds for another apt run

repo_owned() { # repo_owned <path>... — what the script makes in the repo belongs to the repo's owner
    # The panel and every timer run this script as root; the operator's CLI runs
    # it as themselves. A file or folder a root run created would otherwise lock
    # the operator out of it (a root-owned local/ refuses their overlay, a
    # root-owned local/pins.yml refuses their pin). Root hands it over; a normal
    # user already owns what they create, so this is a no-op for them.
    (( $(id -u) == 0 )) || return 0
    chown "$(stat -c '%u:%g' "$SCRIPT_DIR")" "$@"
}

gen_secret() { # gen_secret N -> N letters and digits from /dev/urandom
    local s=""
    while (( ${#s} < $1 )); do s+=$(head -c 64 /dev/urandom | base64 -w0 | tr -dc 'A-Za-z0-9'); done
    echo "${s:0:$1}"
}

# .env has two readers: compose, with a parser of its own (bare, a $ starts a
# variable, a leading quote quotes, a space at either end is trimmed and a
# ' #' starts a comment), and the script, through env_get. A value either
# reads alike bare, or is written in compose's double-quoted form with \, "
# and $ escaped (\\ \" \$) — that form holds any one-line value, spaces,
# quotes, $ and \ included (proven against compose: scripts/test-secrets.sh).
# env_set writes the quoted form only where the bare one would be misread, so
# an ordinary value stays as it always was; env_get reads both.
env_needs_quotes() { # env_needs_quotes VALUE — rc 0 when its bare form would read differently in compose
    [[ "$1" == *'$'* || "$1" =~ ^[\"\'] || "$1" =~ ^[[:space:]] || "$1" =~ [[:space:]]$ || "$1" =~ [[:space:]]# ]]
}
env_encode() { # env_encode VALUE -> the .env form both readers read as VALUE
    local v=$1
    env_needs_quotes "$v" || { printf '%s\n' "$v"; return 0; }
    v=${v//\\/\\\\}; v=${v//\"/\\\"}; v=${v//\$/\\\$}
    printf '"%s"\n' "$v"
}
env_decode() { local v; env_decode_to v "$1"; printf '%s\n' "$v"; }   # env_decode RAW -> the value a well-formed .env form stands for (env_raw_check says whether it is)
env_decode_to() { # env_decode_to VAR RAW — env_decode into VAR, no subshell (a loop over .env pays one per key otherwise)
    local _r=$2 _out="" _i _c
    if [[ ${#_r} -lt 2 || "$_r" != \"*\" ]]; then printf -v "$1" '%s' "$_r"; return 0; fi
    _r=${_r:1:${#_r}-2}
    for (( _i = 0; _i < ${#_r}; _i++ )); do
        _c=${_r:_i:1}
        if [[ "$_c" == \\ ]]; then _i=$((_i + 1)); _c=${_r:_i:1}; fi   # \\ \" \$: the character itself
        _out+=$_c
    done
    printf -v "$1" '%s' "$_out"
}
env_raw_check() { # env_raw_check KEY RAW [hidden] — why RAW is no .env form both readers read alike, into RAW_PROBLEM (the caller's local; "" when it is), no subshell; hidden: a secret, never shown
    local k=$1 r=$2 shown="'$2'" inner i c
    [[ "$r" == [\"\']* ]] && shown=$r   # a quoted value shows as written
    [[ "${3:-}" == hidden ]] && shown="(hidden)"
    case "$r" in
        \'*) RAW_PROBLEM="$k=$shown is in single quotes, which compose and the script read differently — write it bare, or in double quotes with \\ \" and \$ escaped"; return ;;
        \"*)
            if [[ ${#r} -lt 2 || "$r" != *\" ]]; then
                # a closing quote with text after it (a comment), or none at all
                if [[ "${r:1}" =~ (^|[^\\])(\\\\)*\" ]]; then RAW_PROBLEM="$k=$shown has text after its closing quote — a comment goes on its own line above"
                else RAW_PROBLEM="$k=$shown opens a double quote it never closes"; fi
                return
            fi
            inner=${r:1:${#r}-2}
            for (( i = 0; i < ${#inner}; i++ )); do
                c=${inner:i:1}
                if [[ "$c" == \\ ]]; then
                    i=$((i + 1)); c=${inner:i:1}
                    [[ "$c" == \\ || "$c" == \" || "$c" == \$ ]] && continue
                    [[ -z "$c" ]] && { RAW_PROBLEM="$k=$shown opens a double quote it never closes (its last quote is escaped)"; return; }
                    RAW_PROBLEM="$k=$shown holds \\$c in double quotes, which compose reads as an escape — write a backslash as \\\\"; return
                elif [[ "$c" == \" ]]; then RAW_PROBLEM="$k=$shown has a \" inside its quotes — write it as \\\" (or a comment after it goes on its own line above)"; return
                elif [[ "$c" == \$ ]]; then RAW_PROBLEM="$k=$shown has a \$ inside its quotes, which compose reads as a variable — write it as \\\$"; return
                fi
            done
            return ;;
    esac
    if [[ "$r" == *'$'* ]]; then RAW_PROBLEM="$k=$shown holds a \$, which compose reads as a variable — write the value in double quotes with \$ escaped: $k=\"…\\\$…\""; return; fi
    if [[ "$r" =~ [[:space:]]# ]]; then RAW_PROBLEM="$k=$shown has a comment after the value: the script reads it as part of the value. Move the comment to its own line above."; return; fi
    if [[ "$r" =~ ^[[:space:]] || "$r" =~ [[:space:]]$ ]]; then RAW_PROBLEM="$k=$shown starts or ends with a space, which compose drops and the script keeps — put the value in double quotes"; return; fi
}

# One rule for every secret — a password, key or token, typed, pasted or
# answered: it fits on one line, with no control characters (a newline or a
# tab). Everything else is carried exactly — spaces, quotes, $ and \ through
# the quoted .env form above, and every API call encodes its own (jq --arg,
# --data-urlencode, base64). A limit an app has of its own belongs to that
# app's login (<stem>_logins options, lib/logins.sh), never here.
secret_ok() { # secret_ok VALUE — rc 0 when VALUE passes the rule (empty passes: whether it may be empty is the caller's)
    [[ ! "$1" =~ [[:cntrl:]] ]]
}
SECRET_RULE="one line, with no control characters (a newline or a tab)"

# KEY -> what an empty or absent KEY means: the .env schema's default column,
# loaded once per run (env_defaults_load, lib/env.sh) — the only place one is written
declare -gA ENV_DEFAULT=()
env_or_note() { local v; v=$(env_get "$1"); echo "${v:-$2}"; }   # env_or_note <key> <note> — for display: the value, or the note when it has none
uid_free() { # uid_free ID — rc 0 when no host user and no host group holds ID (the stack's own included: a service's user is made by provision)
    ! getent passwd "$1" >/dev/null 2>&1 && ! getent group "$1" >/dev/null 2>&1
}
uid_max() { # the highest numeric <SVC>_UID in .env; empty when there is none (the callers fall back to UID_BASE)
    # no UID yet is an answer, an unreadable .env a failure: written as a pipe,
    # grep's "no match" ended the run under pipefail before any fallback (Nov 2026)
    # a key at the line's start: a commented-out #FOO_UID=… raised the base (a code review, Dec 2026)
    local l; l=$(grep -E '^[A-Z0-9_]+_UID=[0-9]+' "$ENV_FILE") || [[ $? == 1 ]] || return 1
    cut -d= -f2 <<<"$l" | sort -n | tail -1
}
# env_get reads .env whole, in bash, on every call, and finds the key's last
# line (compose's rule) with two regex tests: no process, nothing cached to
# go stale. A grep and a tail per call were ~3 ms, from 700 places; a parse
# of every line, cached on the text, ~10 ms whenever the text had changed or
# the call ran in a $( ) — most calls (Dec 2026)
env_get() { # env_get <key> -> its .env value; empty or absent: the schema's default (none: empty)
    # one rule for both readers of .env: compose's ${KEY:-x} means the same
    (( $# == 1 )) || die "env_get $1: a default is written in the .env schema (lib/env.schema.tsv, services/*/env.tsv), never at the call"
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "env_get '$1': not a variable name"
    local text="" nl=$'\n' raw="" v="" re
    IFS= read -r -d '' text 2>/dev/null < "$ENV_FILE" || true   # whole: no NUL ends it early; no file: empty
    text=$nl$text
    # present first: the greedy match below takes ~20 ms to fail on a 400-line file, ~0.3 ms to succeed
    if [[ "$text" =~ $nl$1= ]]; then
        re=".*$nl$1=([^$nl]*)"   # greedy: the last line for the key
        [[ "$text" =~ $re ]] && raw=${BASH_REMATCH[1]}
        env_decode_to v "$raw"   # the value, as compose reads it too (env_encode)
    fi
    # printf, not echo: a value such as -n or -e is a value, never an option
    if [[ -n "$v" ]]; then printf '%s\n' "$v"; else printf '%s\n' "${ENV_DEFAULT[$1]-}"; fi
}

env_del() { # env_del VAR — remove a variable entirely (no .env: nothing to remove)
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "env_del '$1': not a variable name"
    [[ -e "$ENV_FILE" ]] || return 0
    env_locked sed -i "/^$1=/d" "$ENV_FILE"
}

# Who holds a lock file — said in a lock's refusal, so nobody needs fuser
# (psmisc, not on a minimal Debian). First the stack's own runs in progress
# (its timers' services: systemctl, no root needed) — the likely holder, by
# name. /proc/locks names the process that took the lock (world-readable, no
# root): for the stack's locks that is the flock command, gone at once — the
# shell that ran it holds the lock by its descriptor, and so does any child
# that inherited it (a sudo keepalive's sleep did, Dec 2026), so every
# process with the file open is listed too — another user's only with root
# or a sudo that asks nothing. A refusal that said only "took the lock and
# has exited" left the nightly backup to be found by hand (the test box, 30
# Dec 2026).
lock_units() { # -> a line for each of the stack's services running now (a timer's run: a oneshot is "activating" while it runs)
    command -v systemctl >/dev/null 2>&1 || return 0
    local u d t
    while read -r u _; do
        [[ "$u" == mediastack-*.service ]] || continue
        d=$(systemctl show -p Description --value "$u" 2>/dev/null) || d=""
        t=$(systemctl show -p ExecMainStartTimestamp --value "$u" 2>/dev/null | awk '{ print $3 }') || t=""
        echo "  $u is running${t:+ (since $t)}${d:+: $d} — the likely holder (systemctl status $u)"
    done < <(systemctl list-units --type=service --state=activating --no-legend --plain 'mediastack-*' 2>/dev/null || true)
}

lock_holders() { # lock_holders FILE -> lines naming who holds, waits on or has FILE open ('' when nobody)
    local f="$1" dev ino key pid state seen=" $BASHPID " pat fds="" note=""
    [[ -e "$f" ]] || return 0
    lock_units
    read -r dev ino < <(stat -L -c '%d %i' "$f") || return 0
    # /proc/locks writes the device as MAJOR:MINOR in hex (the kernel's new_encode_dev split)
    key=$(printf '%02x:%02x:%s' $(( ((dev >> 8) & 0xfff) | ((dev >> 32) & ~0xfff) )) $(( (dev & 0xff) | ((dev >> 12) & ~0xff) )) "$ino")
    while read -r pid state; do
        if [[ -d /proc/$pid ]]; then
            [[ "$seen" == *" $pid "* ]] && continue
            echo "  pid $pid $(lock_proc "$pid") — $state"
        else
            echo "  pid $pid took the lock and has exited (a flock run for its caller): its caller holds it now, or a process that inherited it"
        fi
        seen+="$pid "
    done < <(awk -v k="$key" '{ w = ($2 == "->"); if ($(6 + w) == k) print $(5 + w), (w ? "waiting for it" : "holds it") }' /proc/locks 2>/dev/null)
    pat=$(printf '%s' "$f" | sed 's/[][*?\\]/\\&/g')   # find -lname takes a pattern; the path, literally
    # find's rc is no answer here: a process that ends mid-walk is an error to it
    if (( EUID == 0 )); then fds=$(find /proc/[0-9]*/fd -maxdepth 1 -lname "$pat" 2>/dev/null || true)
    elif sudo -n true 2>/dev/null; then fds=$(sudo -n find /proc/[0-9]*/fd -maxdepth 1 -lname "$pat" 2>/dev/null || true)
    else
        fds=$(find /proc/[0-9]*/fd -maxdepth 1 -lname "$pat" 2>/dev/null || true)
        note="  (other users' processes are not readable without sudo: sudo ls -l /proc/*/fd | grep -F $f)"
    fi
    while read -r pid; do
        [[ -n "$pid" ]] || continue
        [[ "$seen" == *" $pid "* ]] && continue
        seen+="$pid "
        [[ -n "$(tr -d '\0' 2>/dev/null < "/proc/$pid/cmdline")" ]] || continue   # gone since, or a kernel thread (/proc sizes read 0: no -s)
        echo "  pid $pid $(lock_proc "$pid") — has it open (holds it by inheritance, or waits)"
    done < <(sed -E 's#^/proc/([0-9]+)/fd/.*#\1#' <<<"$fds" | sort -un)
    [[ -z "$note" ]] || echo "$note"
}

lock_proc() { # lock_proc PID -> "(user, running H:MM:SS): command line"
    local who age cmd
    who=$(stat -c %U "/proc/$1" 2>/dev/null) || who="?"
    age=$(ps -o etime= -p "$1" 2>/dev/null) || age="?"
    cmd=$(tr '\0' ' ' 2>/dev/null < "/proc/$1/cmdline" | cut -c1-160) || cmd="?"
    echo "($who, running ${age// /}): ${cmd% }"
}

lock_holders_said() { # lock_holders_said FILE -> lock_holders, or a line saying nobody was found
    local h; h=$(lock_holders "$1")
    [[ -n "$h" ]] && echo "$h" || echo "  (no process has it now — it was let go a moment ago: try again)"
}

# .env's write lock: every read-modify-write of .env (env_set, env_del, a whole
# migration) one at a time, across processes. The stack's lock (maint_lock)
# does not cover them all: access tier writes .env without it, and every
# command migrates .env on load — the 5-minute VPN check too, mid-upgrade.
# Two at once and one change was lost (a code review's finding, Dec 2026).
# Re-entrant within a process; a process that dies lets go with it.
ENV_LOCK_HELD=0
ENV_LOCK_WAIT=60   # seconds
env_locked() { # env_locked CMD ARG... — CMD with .env's write lock held
    if (( ENV_LOCK_HELD )); then "$@"; return; fi
    local f="$LOCAL_DIR/env.lock" fd rc
    [[ -e "$f" ]] || { mkdir -p "$LOCAL_DIR"; : >> "$f"; }
    exec {fd}<"$f"   # read-only: a lock file root made stays usable by the repo's owner
    flock -w "$ENV_LOCK_WAIT" "$fd" || { exec {fd}<&-; die "another run has held .env's lock ($f) for ${ENV_LOCK_WAIT}s — held by:
$(lock_holders_said "$f")"; }
    ENV_LOCK_HELD=1
    "$@"; rc=$?   # plainly, so set -e still stops a failed step (and the lock goes with the process)
    ENV_LOCK_HELD=0; exec {fd}<&-
    return "$rc"
}

# Pending work the script tracks for itself (a re-point after a VPN toggle, an
# ownership handover) — not settings, so not in .env: one file per marker in
# local/state/, holding its value. Absent = nothing pending.
state_get() { local v=""; IFS= read -r -d '' v 2>/dev/null < "$STATE_DIR/$1" || true; printf '%s' "$v"; }   # nothing pending reads as empty; its bytes as cat gave them, no process
state_set() {
    # the folder its owner's alone (700): some hold secrets (configure's notification
    # URLs), and a file made before files were 600 stayed 644 until written again —
    # the folder closes them all (a code review, Dec 2026)
    [[ -d "$STATE_DIR" ]] || { mkdir -p "$LOCAL_DIR"; ( umask 077; mkdir "$STATE_DIR" ); repo_owned "$LOCAL_DIR" "$STATE_DIR"; }
    # written beside it, then renamed over it: a reader (another run, unlocked) sees the old
    # value or the new, never the empty file between truncate and write (Dec 2026)
    local tmp; tmp=$(umask 077; mktemp "$STATE_DIR/.$1.XXXXXX")
    printf '%s\n' "$2" > "$tmp"; chmod 600 "$tmp"; mv -f "$tmp" "$STATE_DIR/$1"; repo_owned "$STATE_DIR/$1"
}
state_del() { rm -f "$STATE_DIR/$1"; }

env_set() { # env_set VAR value  (idempotent upsert, preserves file order; under .env's write lock)
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "env_set '$1': not a variable name"
    # a newline would end the value and start a line of its own — a key of
    # whoever wrote the value. Every writer checks where it asks; this is the backstop
    [[ ! "$2" =~ [[:cntrl:]] ]] || die "refusing to write $1: a value in .env must be $SECRET_RULE"
    env_locked _env_set "$1" "$2"
}
_env_set() { # env_set's write, its lock held
    local var="$1" val
    val=$(env_encode "$2")   # quoted only where compose would read it differently
    [[ -e "$ENV_FILE" ]] || { ( umask 077; : > "$ENV_FILE" ); repo_owned "$ENV_FILE"; }
    if grep -qE "^${var}=" "$ENV_FILE"; then
        # sed with | delimiter; escape | and & in value. The script goes in on
        # stdin (-f -): a value is often a secret, and ps shows a command line
        local esc=${val//\\/\\\\}; esc=${esc//|/\\|}; esc=${esc//&/"\\&"}
        printf 's|^%s=.*|%s=%s|\n' "$var" "$var" "$esc" | sed -i -f - "$ENV_FILE"
    else
        echo "${var}=${val}" >> "$ENV_FILE"
    fi
}

# --------------------------------------------------------------- prompts --
# Interactive questions shared by configure, new-service, traefik-setup and
# wire. Each answer lands in REPLY_VAL.
explain() { echo; hr "$1"; shift; printf '%s\n' "$@"; echo; }

ask_valid() { # ask_valid TYPE VAR "prompt" "default" "what it must be" -> REPLY_VAL, once env_type_ok TYPE accepts it
    # A refused answer is said and asked again — and never becomes the default
    # (found live: "alethio36" refused as an email, then offered as the default,
    # so Enter re-sent it until someone typed the whole address)
    while true; do
        ask "$2" "$3" "$4"
        env_type_ok "$1" "$REPLY_VAL" && return 0
        fail "'$REPLY_VAL' is not $5."
    done
}

# How every question looks (test-prompts.sh holds them to it):
#   a value             Prompt [default]:          no brackets when there is no default
#   one of a few words  Prompt (a/b/c) [default]:  the choices in ( ), the default in [ ]
#   yes or no           Question? [Y/n] / [y/N]:   confirm_yes / confirm — the capital is the default
#   hidden input        Prompt (input hidden):     and "Enter = ..." for what an empty answer does
ask() { # ask VAR "prompt" "default" -> sets REPLY_VAL
    prompt_guard "$2"
    local def="$3" ans hint=""
    [[ -n "$def" ]] && hint=" [$def]"
    # input that has ended is no answer: a question asked again would spin forever.
    # -e: line editing in a terminal (arrows move the cursor, Tab completes a path)
    read -e -r -p "$2$hint: " ans || [[ -n "$ans" ]] || die "no answer to '$2': the input ended"
    REPLY_VAL="${ans:-$def}"
}

# A verb's answers file (--answers; new-service, add-mount): KEY=value lines, # comments.
# va_ask and va_yes take an answer from it first; a key it leaves out takes its
# question's default (said, never silent), and one with no default stops the run
# naming the key. With no answers file they ask at a terminal, and refuse without one.
declare -gA VA=()   # the answers file's keys
VA_ON=0             # 1: unattended (an answers file was given)
VA_VERB=""          # whose answers: the verb, in every message

va_load() { # va_load FILE — into VA (quotes around a value taken off); VA_ON=1. Yours alone, as configure's
    # answers file (lib/answers.sh): one can hold a password, a share's login or an app's secret
    local l k v n=0
    [[ -f "$1" ]] || die "$VA_VERB: the answers file '$1' is not there"
    [[ "$(stat -c %u "$1")" == "$(id -u)" ]] || die "$VA_VERB: $1 is not yours — an answers file can hold secrets: make it yours (chown) and readable by you alone (chmod 600)"
    (( 8#$(stat -c %a "$1") & 8#077 )) && die "$VA_VERB: $1 can be read by others ($(stat -c %a "$1")) — an answers file can hold secrets: chmod 600 $1"
    VA=()
    while IFS= read -r l || [[ -n "$l" ]]; do
        n=$((n + 1)); l=${l%$'\r'}
        [[ -z "${l//[[:space:]]/}" || "$l" =~ ^[[:space:]]*# ]] && continue
        [[ "$l" =~ ^[[:space:]]*([A-Za-z0-9_./-]+)[[:space:]]*=(.*)$ ]] || die "$VA_VERB: $1:$n is no KEY=value line: $l"
        k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]] && v=${BASH_REMATCH[1]}
        VA[$k]=$v
    done < "$1"
    VA_ON=1
}

va_ask() { # va_ask KEY CHECK "prompt" "default" "what it must be" -> REPLY_VAL: the answers file's, else asked until CHECK passes
    # CHECK is a function, with arguments of its own ahead of the answer ("ns_one_of 80 81"): split on purpose
    # shellcheck disable=SC2086
    local key=$1 check=$2 q=$3 def=$4 want=$5
    if [[ -n "${VA[$key]+x}" ]]; then
        REPLY_VAL=${VA[$key]}
        [[ -z "$REPLY_VAL" && -n "$def" ]] && REPLY_VAL=$def
        $check "$REPLY_VAL" || die "$VA_VERB: the answers file's $key=$REPLY_VAL — want $want"
        return 0
    fi
    if (( VA_ON )) && [[ -n "$def" ]]; then   # an answers file leaves out what it takes as the default: said, never silent
        REPLY_VAL=$def
        $check "$REPLY_VAL" || die "$VA_VERB: $key's default '$def' is not $want — add $key=… to the answers file"
        info "$key=$def (not in the answers file: its default)"
        return 0
    fi
    [[ -t 0 ]] && (( ! VA_ON )) || die "$VA_VERB: no answer for '$key' ($q) — add $key=… to the answers file, or run it at a terminal"
    while true; do
        ask REPLY_VAL "$q" "$def"
        $check "$REPLY_VAL" && return 0
        fail "'$REPLY_VAL' is not $want."
    done
}

va_yes() { # va_yes KEY "question" y|n -> rc 0 for yes: the answers file's (yes/no/y/n/true/false), else asked
    local key=$1 q=$2 def=$3 v
    if [[ -n "${VA[$key]+x}" ]]; then
        v=${VA[$key],,}; [[ -n "$v" ]] || v=$def
        case "$v" in y|yes|true) return 0 ;; n|no|false) return 1 ;; *) die "$VA_VERB: the answers file's $key=${VA[$key]} — want yes or no" ;; esac
    fi
    if (( VA_ON )); then info "$key=$( [[ "$def" == y ]] && echo yes || echo no) (not in the answers file: its default)"; [[ "$def" == y ]]; return; fi
    [[ -t 0 ]] || die "$VA_VERB: no answer for '$key' ($q) — add $key=yes|no to the answers file, or run it at a terminal"
    if [[ "$def" == y ]]; then confirm_yes "$q"; else confirm "$q"; fi
}

ask_token() { # ask_token "prompt" "current" [optional] -> REPLY_VAL; pasted secrets:
    # hidden input, single entry (no typo-confirm — it's pasted), Enter
    # keeps the current value when one exists, skips ("") when optional,
    # and is refused otherwise.
    prompt_guard "$1"
    local a hint=""
    [[ -n "${2:-}" ]] && hint=" [Enter keeps the current one]"
    while true; do
        read -r -s -p "$1${hint}: " a || [[ -n "$a" ]] || { echo; die "no answer to '$1': the input ended"; }; echo
        hidden_clean "$a"; a=$HIDDEN_VAL
        if [[ -z "$a" ]]; then
            [[ -n "${2:-}" ]] && { REPLY_VAL="$2"; info "keeping the current value"; return 0; }
            [[ "${3:-}" == optional ]] && { REPLY_VAL=""; return 0; }
            warn "this value is required — paste it (input hidden)"
            continue
        fi
        REPLY_VAL="$a"; return 0
    done
}

ask_secret_token() { # ask_secret_token "prompt" "current" [optional] -> REPLY_VAL: a pasted secret for .env (ask_token), asked again until it passes the rule
    while true; do
        ask_token "$@"
        secret_ok "$REPLY_VAL" && return 0
        fail "That won't do: a secret must be $SECRET_RULE."
        set -- "$1" "" "${3:-}"   # Enter must not keep a refused value
    done
}

ask_secret() { # ask_secret "prompt" "generated-default" -> REPLY_VAL
    # Never echoes. Enter accepts the generated default (view: credentials);
    # a typed password must be entered twice to guard against blind typos.
    prompt_guard "$1"
    local a b
    while true; do
        # IFS=: a space typed at either end is kept, and refused, never trimmed unseen
        IFS= read -r -s -p "$1 [Enter = accept a generated one]: " a || [[ -n "$a" ]] || { echo; die "no answer to '$1': the input ended"; }; echo
        if [[ -z "$a" ]]; then
            REPLY_VAL="$2"
            info "using a generated password — view any time: ./mediastack.sh credentials"
            return 0
        fi
        IFS= read -r -s -p "Confirm password: " b || [[ -n "$b" ]] || { echo; die "no answer to 'Confirm password': the input ended"; }; echo
        [[ "$a" == "$b" ]] || { fail "Passwords do not match — try again."; continue; }
        secret_ok "$a" || { fail "That password won't do: $SECRET_RULE."; continue; }
        REPLY_VAL="$a"; return 0
    done
}

ask_time() { # ask_time [DEFAULT] — 24h HH:MM prompt with validation -> REPLY_VAL
    while true; do
        ask UPD_TIME "Time (24h, HH:MM)" "${1:-04:00}"
        [[ "$REPLY_VAL" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && return 0
        fail "'$REPLY_VAL' is not a valid HH:MM time (e.g. 04:00, 23:30)."
    done
}

sched_time_after() { # sched_time_after EXPR -> HH:MM one hour after EXPR's time (04:00 when EXPR has none)
    local h m
    [[ "$1" =~ ([0-9]{1,2}):([0-9]{2})(:[0-9]{2})?$ ]] || { echo 04:00; return 0; }
    h=$(( (10#${BASH_REMATCH[1]} + 1) % 24 )); m=${BASH_REMATCH[2]}
    printf '%02d:%s\n' "$h" "$m"
}
sched_words() { # sched_words EXPR -> the wizard's words for it ("never" when empty)
    case "$1" in
        "")                  echo never ;;
        "*-*-* "*)           echo "daily ${1#"*-*-* "}" ;;
        "Mon..Fri "*)        echo "weekdays ${1#Mon..Fri }" ;;
        "Sat,Sun "*)         echo "weekends ${1#Sat,Sun }" ;;
        *)                   echo "$1" ;;
    esac
}

# jq: every --arg and --argjson value kept off jq's command line, which ps
# shows any user on the host — they carry passwords, keys, and entries that
# hold them. The stack's jq is this function (the binary is `command jq`), so
# every call, and every one written later, is covered without a rule to keep:
# the values go in on one file descriptor, a line each (backslash and newline
# escaped, no process forked for it), and are bound to their
# names ahead of the filter — `$v[0] as $name | FILTER`: the same names, the
# same values. A call with neither option runs jq as it is. A --argjson value
# that is not JSON stops the call when the filter runs (fromjson), not before
# it reads its input: with no input at all it is not seen. $ARGS is as jq's
# own makes it.
jq() {
    local a; for a in "$@"; do [[ "$a" == --arg || "$a" == --argjson ]] && break; done
    [[ "$a" == --arg || "$a" == --argjson ]] || { command jq "$@"; return; }
    local -a opts=() rest=() kinds=() names=() vals=()
    local filter="" have=0 pre i obj=""
    while (( $# )); do
        case "$1" in
            --arg|--argjson)
                (( $# >= 3 )) || die "jq: $1 needs a name and a value"
                [[ "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "jq: '$2' is not a name $1 can bind"
                kinds+=("$1"); names+=("$2"); vals+=("$3"); shift 3 ;;
            --slurpfile|--rawfile) (( $# >= 3 )) || die "jq: $1 needs a name and a file"; opts+=("$1" "$2" "$3"); shift 3 ;;
            --indent) opts+=("$1" "$2"); shift 2 ;;
            -f|--from-file|-L) die "jq: $1 with --arg is not supported by the stack's jq (lib/common.sh)" ;;
            -?*) opts+=("$1"); shift ;;
            *) if (( have )); then rest+=("$1"); else filter=$1; have=1; fi; shift ;;
        esac
    done
    # one line each, its backslashes and newlines escaped (no fork: a here-string on fd 3)
    local data="" v
    for v in "${vals[@]}"; do v=${v//\\/\\\\}; data+="${v//$'\n'/\\n}"$'\n'; done
    pre='($__jq_vals | split("\n") | map(gsub("\\\\(?<c>[n\\\\])"; if .c == "n" then "\n" else "\\" end))) as $__jq_v | '
    for i in "${!names[@]}"; do
        if [[ "${kinds[i]}" == --arg ]]; then pre+="\$__jq_v[$i] as \$${names[i]} | "
        else pre+="(\$__jq_v[$i] | fromjson) as \$${names[i]} | "; fi
        obj+="${obj:+, }\$${names[i]}"
    done
    pre+="(\$ARGS | .named = ((.named | del(.__jq_vals)) + {$obj})) as \$ARGS | "   # \$ARGS.named as jq's own
    command jq "${opts[@]}" --rawfile __jq_vals /dev/fd/3 "$pre$filter" "${rest[@]}" 3<<<"$data"
}

# ------------------------------------------------------------ filesystem --
abspath() { case "$1" in /*) echo "$1" ;; *) echo "$SCRIPT_DIR/${1#./}" ;; esac; }
# scurl: curl with what it carries off its command line, which ps shows any
# user on the host — the headers (keys, tokens), the login, the body, the
# cookie and the URL (some carry a key: ?apikey=, a webhook's token) go into a
# config read through a pipe; only the timing and output options stay. Takes
# curl's own options; one it does not know is refused (a valued one would
# take the next argument for a URL). Inside a container (another curl, not
# the host's), a line may run curl itself, marked: # curl-ok: <why>
scurl() {
    local cfg="" a v
    local -a keep=()
    while (( $# )); do
        a=$1; shift
        case "$a" in
            -H|--header|-u|--user|-d|--data|--data-raw|--data-binary|--data-urlencode|-b|--cookie)
                (( $# )) || die "scurl: $a needs a value"
                case "$a" in -H) a=header ;; -u) a=user ;; -d) a=data ;; -b) a=cookie ;; *) a=${a#--} ;; esac
                # curl's config: a quoted value takes \\ \" \t \n \r as escapes
                v=${1//\\/\\\\}; v=${v//\"/\\\"}; v=${v//$'\t'/\\t}; v=${v//$'\n'/\\n}; v=${v//$'\r'/\\r}
                cfg+="$a = \"$v\""$'\n'; shift ;;
            -m|--max-time|--connect-timeout|-X|--request|-o|--output|-w|--write-out|-c|--cookie-jar|-D|--dump-header|-A|--user-agent|--resolve)
                (( $# )) || die "scurl: $a needs a value"
                keep+=("$a" "$1"); shift ;;
            -*)
                [[ "$a" =~ ^-[sSfL46]+$ || "$a" =~ ^--(silent|show-error|fail|location|ipv4|ipv6)$ ]] \
                    || die "scurl: '$a' is not an option it knows — add it to scurl (lib/common.sh), with a value or without"
                keep+=("$a") ;;
            *)
                v=${a//\\/\\\\}; v=${v//\"/\\\"}
                cfg+="url = \"$v\""$'\n' ;;
        esac
    done
    command curl -K <(printf '%s' "$cfg") "${keep[@]}"   # curl-ok: scurl itself
}

# A root is deleted whole by nuke (CONFIG/CACHE/TRANSCODE) or uninstall (CONFIG):
# never a system or shared folder, the home folder, or one holding this repo.
ROOT_SHARED=(/ /bin /boot /dev /etc /home /lib /lib32 /lib64 /media /mnt /opt /proc /root /run /sbin /srv /sys /tmp /usr /var)
root_unsafe() { # root_unsafe PATH -> why PATH can never be a mediastack root ("" when it can)
    local p s; p=$(realpath -m -- "$(abspath "$1")")
    for s in "${ROOT_SHARED[@]}"; do
        [[ "$p" == "$s" ]] && { echo "'$p' is a system or shared folder — mediastack's roots are its own (nuke deletes them whole): give it a folder of its own"; return 0; }
    done
    [[ -n "${HOME:-}" && "$p" == "$(realpath -m -- "$HOME")" ]] && { echo "'$p' is your home folder — mediastack's roots are its own (nuke deletes them whole): give it a folder of its own"; return 0; }
    local repo; repo=$(realpath -m -- "$SCRIPT_DIR")   # paths compared resolved: a symlinked checkout is still the repo
    [[ "$repo/" == "$p/"* ]] && { echo "'$p' holds this repo folder ($repo) — nuke would delete the repo with it: give it a folder of its own"; return 0; }
    return 0
}
# ---- a path that may not answer: a hung share (a hard NFS mount whose server is gone) ----
# Anything that looks at such a path waits in the kernel, unkillable but by a
# fatal signal — bash's own [[ -e ]] included. doctor probes each of the
# stack's folders once, with a time limit (path_answers), and every check
# after it skips the ones that did not answer (path_in_hung) instead of
# waiting forever (found live, 22 Dec 2026: doctor stuck in findmnt --target).
PATH_WAIT=5
HUNG_PATHS=()
with_limit() { # with_limit CMD ARG... — CMD, stopped after PATH_WAIT seconds and killed 2 later (a look that waits in the kernel stops only so); a function of that name (a test's stand-in) runs as it is
    if declare -F "$1" >/dev/null; then "$@"; else timeout -k 2 "$PATH_WAIT" "$@"; fi
}
path_answers() { # path_answers PATH — rc 0 when a look at it answers within PATH_WAIT seconds; 1 when it does not
    local rc=0; with_limit stat -c %d -- "$1" >/dev/null 2>&1 || rc=$?
    (( rc != 124 && rc != 137 ))
}
path_in_hung() { # path_in_hung PATH — rc 0 when PATH is one that did not answer, or below one (compared as spelled, tidied by realpath -ms: it reads nothing)
    (( ${#HUNG_PATHS[@]} )) || return 1
    local h p; p=$(realpath -ms -- "$1")
    for h in "${HUNG_PATHS[@]}"; do [[ "$p" == "$h" || "$p" == "$h/"* ]] && return 0; done; return 1
}
path_resolve() { # path_resolve PATH — realpath -m, except in or below a path that did not answer: realpath -m reads every folder of the path to follow its links, and waits there in the kernel (found live, 22 Dec 2026); -ms only tidies the spelling
    if path_in_hung "$1"; then realpath -ms -- "$1"; else realpath -m -- "$1"; fi
}
fstype_of() { path_in_hung "$1" && { echo unknown; return 0; }; with_limit findmnt -rn -o FSTYPE --target "$1" 2>/dev/null || echo unknown; }
fsdev_of()  { path_in_hung "$1" && { echo 0; return 0; }; with_limit stat -c %d "$1" 2>/dev/null || echo 0; }
fs_source_of() { # the device behind a path; a btrfs subvolume ("/dev/sda2[/@x]") counts as its filesystem
    local src; src=$(timeout 5 findmnt -rn -o SOURCE --target "$1" 2>/dev/null | sed -n 1p) || true
    echo "${src%%\[*}"
}
fs_shared() { # fs_shared PATH PATH -> the source both live on (exit 1 when they differ or either is unknown)
    local a b; a=$(fs_source_of "$1"); b=$(fs_source_of "$2")
    [[ -n "$a" && "$a" == "$b" ]] && echo "$a"
}
