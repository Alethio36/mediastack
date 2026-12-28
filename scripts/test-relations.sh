#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-relations.sh — wire from each folder (docs/design-wire.md; MVP 12b):
#   the reader (lib/wirefile.sh)
#   * a wire.tsv is read line by line: format first, need/want/offer/after/
#     family/blind; comments, blank lines and CRLF endings allowed
#   * a file of the stack's own that is wrong stops, naming its file and line:
#     no format, format not first, a newer format, an unknown word, a relation
#     lib/relations.tsv does not define, an after naming no service, a value
#     on blind, a second family, a third field
#   * a household's own (custom/services) that is wrong is said and left out;
#     the stack's own are still read; an own one cannot take a core name
#   * the order: providers first (tsort), after lines kept, a cycle stops with
#     its services named
#   relation_connect (lib/roles.sh)
#   * the consumer family's connect first, else the provider's; neither: stop
#     (a household's own service: said, left out — no code calls its API)
#   * a want with nothing enabled: undone where its pair has disconnect code,
#     else nothing, quietly; a need: a wire failure naming who could offer it
#   * a provider whose credentials are not made yet: said once, nothing called
#   the stack's own files
#   * every services/*/wire.tsv reads; a provider shipping a template offers
#     the relation, and one offering a relation with templates ships one per
#     consumer family; every consumer of a pair relation has a connect on its
#     side or on its providers'; a relation's setting is in the .env schema
#   * the loop's order keeps every edge and the steps WIRE_ROLES once held;
#     each pair runs at the turn of the app whose code connects it
#   the loop (lib/wire.sh)
#   * each setup, its own pairs, its done hook, then the pairs its code
#     connects for others; a halted setup, session or connect stops what
#     needs it; a section signs the others in; a section not enabled undoes;
#     --verify skips a blind family; every hook called bare
#   a household's own provider: its template from its folder, checked before
#     use; refused: said once, left out, never a failure; joined: said once ever
#   * the relations table in the docs is the registry's (relations-doc.sh)
#   * the stack's own pairs: whose side connects (Apprise for the arrs'
#     entries, each other app its own — Prowlarr too); Apprise off: authentik's
#     alerts off; ClamAV off: the gate off; Seerr takes films and series only
# Sources the real entrypoint (minus its last line, main "$@").
#
#   scripts/test-relations.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo=$PWD

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +E; trap - ERR

warn() { echo "WARN $*"; }; info() { echo "INFO $*"; }; ok() { echo "OK $*"; }
wfail() { WIRE_FAILS=$((WIRE_FAILS + 1)); echo "FAIL $*"; }
w_pends() { echo "PENDS $*"; }
WIRE_DRY=0 WIRE_FAILS=0

# ---- the stack's own files ----
fresh() { REL_LOADED=0; WF_SERVICES=(); WF_NEED=(); WF_WANT=(); WF_OFFER=(); WF_AFTER=(); WF_FAMILY=(); WF_BLIND=(); WF_FILE=(); WF_OWN=(); WF_RELS=(); }
rel_load >/dev/null || fail_ "the stack's own wire.tsv files do not read"; pass
for f in services/*/provides/*.json; do
    [[ -e "$f" ]] || continue
    p=${f#services/}; p=${p%%/*}; b=$(basename "$f" .json); r=${b%.*}
    [[ " ${WF_OFFER[$p]:-} " == *" $r "* ]] || fail_ "$p ships $f but its wire.tsv does not offer $r"
done; pass
for r in "${REL_NAMES[@]}"; do
    [[ "${REL_SHAPE[$r]}" == pair ]] || continue
    for p in $(rel_offered_by "$r"); do
        ls "services/$p/provides/$r".*.json >/dev/null 2>&1 || continue   # a relation without templates
        for c in $(rel_consumers_of "$r"); do
            [[ -e "services/$p/provides/$r.$c.json" ]] || fail_ "$p offers $r with templates, but none for its consumer $c"
        done
    done
done; pass
for s in "${WF_SERVICES[@]}"; do
    for r in ${WF_NEED[$s]} ${WF_WANT[$s]}; do
        [[ "${REL_SHAPE[$r]}" == pair ]] || continue
        rel_fn "$s" "$r" connect >/dev/null && continue
        for p in $(rel_offered_by "$r"); do
            rel_fn "$p" "$r" connect >/dev/null || fail_ "$s wants $r, but neither $(wf_family "$s")_${r//-/_}_connect nor $(wf_family "$p")_${r//-/_}_connect exists"
        done
    done
done; pass
for r in "${!REL_SETTING[@]}"; do
    grep -q "^${REL_SETTING[$r]}"$'\t' lib/env.schema.tsv || fail_ "$r's setting ${REL_SETTING[$r]} is not in lib/env.schema.tsv"
done; pass
# the loop (lib/wire.sh), every service enabled: the order keeps every edge,
# the steps that once stood in WIRE_ROLES' comments hold, and each pair runs at
# the turn of the app whose code connects it — its own family's, else the
# provider's
pick_one() { local p; for p in $(rel_offered_by "$1"); do echo "$p"; return; done; }
order=$( svc_enabled() { [[ -d "services/$1" ]]; }; role_pick() { pick_one "$1"; }; rel_order | paste -sd' ' - )
at() { local i=0 w; for w in $order; do [[ "$w" == "$1" ]] && { echo "$i"; return; }; i=$((i + 1)); done; echo -1; }
while read -r a b; do
    a=$(wf_family "$a"); b=$(wf_family "$b"); [[ "$a" == "$b" ]] && continue
    (( $(at "$a") < $(at "$b") )) || fail_ "$a must come before $b (their wire.tsv files), but the loop runs $b first: $order"
done < <(rel_edges); pass
for ab in "arr apprise" "arr lazylibrarian" "lazylibrarian prowlarr" "lazylibrarian clamav" "arr clamav" "apprise bazarr" "apprise seerr" \
          "authentik jellyfin" "authentik cleanuparr" "authentik navidrome" "authentik olivetin" "jellyfin seerr" "jellyfin wizarr" "qbittorrent arr"; do
    read -r a b <<<"$ab"
    (( $(at "$a") < $(at "$b") )) || fail_ "wire runs $a before $b: $order"
done; pass
( svc_enabled() { [[ -d "services/$1" ]]; }; role_pick_set() { ROLE_PICKED=$(pick_one "$1"); }
  wire_plan all
  for t in "${WIRE_TURNS[@]}"; do
      while read -r c r; do [[ -n "$c" ]] || continue
          rel_fn "$c" "$r" connect >/dev/null && [[ "$(wf_family "$c")" == "$t" ]] || fail_ "$c's $r at $t's turn: its own code must connect it there"
      done <<<"${WIRE_OWN[$t]:-}"
      while read -r c r; do [[ -n "$c" ]] || continue
          ! rel_fn "$c" "$r" connect >/dev/null && wire_offers "$t" "$r" && rel_fn "$(wire_members "$t" | sed -n 1p)" "$r" connect >/dev/null \
              || fail_ "$c's $r at $t's turn: the provider's code must connect it there"
      done <<<"${WIRE_FOR[$t]:-}"
  done ) || exit 1; pass
# a scratch stack: the real registry, services of its own
R=$T/root
mkdir -p "$R/lib" "$R/services/alpha" "$R/services/beta" "$R/services/gamma" "$R/custom/services/mine"
cp lib/relations.tsv "$R/lib/"
dies() { # FILE-CONTENT -> what reading it as one of the stack's own says (rc 0 only when it stopped)
    printf '%b' "$1" > "$R/services/alpha/wire.tsv"
    ( SCRIPT_DIR=$R; fresh; rel_registry_load; wf_read alpha "$R/services/alpha/wire.tsv" 0 ) > "$T/out" 2>&1 && return 1
    return 0
}

# ---- a good file ----
printf '# a comment\n\nformat\t1\r\nneed\tdownload-client\nwant\tlive-tv\r\noffer\tindexer\nafter\tbeta\nfamily\tarr\nblind\n' > "$R/services/alpha/wire.tsv"
( SCRIPT_DIR=$R; fresh; rel_registry_load; wf_read alpha "$R/services/alpha/wire.tsv" 0
  [[ "${WF_NEED[alpha]}|${WF_WANT[alpha]}|${WF_OFFER[alpha]}|${WF_AFTER[alpha]}|${WF_FAMILY[alpha]}|${WF_BLIND[alpha]}" \
     == "download-client|live-tv|indexer|beta|arr|1" ]] ) || fail_ "a good file: every line read (comments, blanks, CRLF)"; pass

# ---- wrong files of the stack's own stop, named ----
check_dies() { dies "$1" || fail_ "$2: it was read"; grep -q "services/alpha/wire.tsv line $3: $4" "$T/out" || fail_ "$2: not named with its line: $(cat "$T/out")"; pass; }
check_dies 'need\tdownload-client\n'              "no format first"     1 "the first line must be"
check_dies '# only a comment\n'                    "no format at all"    1 "no format line"
check_dies 'format\t2\n'                           "a newer format"      1 "format 2 is newer"
check_dies 'format\t1\nneeds\tdownload-client\n'   "an unknown word"     2 "unknown word 'needs'"
check_dies 'format\t1\nwant\tsso\n'                "an unknown relation" 2 "'sso' is no relation"
check_dies 'format\t1\nafter\tnowhere\n'           "after no service"    2 "after 'nowhere': no such service"
check_dies 'format\t1\nblind\tyes\n'               "a value on blind"    2 "blind takes no value"
check_dies 'format\t1\nfamily\ta\nfamily\tb\n'     "a second family"     3 "a second family line"
check_dies 'format\t1\nneed\tlive-tv\textra\n'     "a third field"       2 "more than two fields"
check_dies 'format\t1\nformat\t1\n'                "a second format"     2 "a second format line"

# ---- a household's own: said, left out; the stack's own still read ----
printf 'format\t1\noffer\tdownload-client\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tlive-tv\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\nwant\tdownloads\n' > "$R/custom/services/mine/wire.tsv"
out=$( SCRIPT_DIR=$R; fresh; rel_load; echo "services: ${WF_SERVICES[*]}" ) || fail_ "an own service's wrong file stopped the read: $out"
[[ "$out" == *"WARN your own service's $R/custom/services/mine/wire.tsv line 2: 'downloads' is no relation"*"left out of wire (best effort"* && "$out" == *"services: alpha beta" ]] \
    || fail_ "an own service's wrong file: said, left out, the rest read: $out"; pass
printf 'format\t1\nwant\tlive-tv\n' > "$R/custom/services/mine/wire.tsv"
out=$( SCRIPT_DIR=$R; fresh; rel_load; echo "services: ${WF_SERVICES[*]} own: ${WF_OWN[mine]}" )
[[ "$out" == *"services: alpha beta mine own: 1" ]] || fail_ "a good own file is read, marked as the household's: $out"; pass
mkdir -p "$R/custom/services/beta"; printf 'format\t1\n' > "$R/custom/services/beta/wire.tsv"
out=$( SCRIPT_DIR=$R; fresh; rel_load; echo "beta: ${WF_FILE[beta]}" )
[[ "$out" == *"a service of the stack's own has that name"* && "$out" == *"beta: $R/services/beta/wire.tsv" ]] || fail_ "an own service cannot take a core name: $out"; pass
rm -r "$R/custom/services/beta" "$R/custom/services/mine"

# ---- the order: providers first, after kept, a cycle named ----
svc_enabled() { [[ " alpha beta gamma " == *" $1 "* ]]; }
printf 'format\t1\noffer\tdownload-client\nafter\tgamma\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tdownload-client\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\n' > "$R/services/gamma/wire.tsv"
order=$( SCRIPT_DIR=$R; fresh; rel_order | paste -sd' ' - )
[[ "$order" == "gamma alpha beta" ]] || fail_ "the order: gamma (after), alpha (the provider), then beta: $order"; pass
printf 'format\t1\nwant\tdownload-client\noffer\tlive-tv\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\noffer\tdownload-client\nwant\tlive-tv\n' > "$R/services/beta/wire.tsv"
out=$( SCRIPT_DIR=$R; fresh; rel_order 2>&1 ) && fail_ "a cycle did not stop: $out"
[[ "$out" == *"make a cycle"*alpha*beta* || "$out" == *"make a cycle"*beta*alpha* ]] || fail_ "a cycle names its services: $out"; pass

# ---- relation_connect ----
printf 'format\t1\noffer\tlive-tv\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tlive-tv\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\nneed\tlive-tv\n' > "$R/services/gamma/wire.tsv"
PICK=alpha
role_pick() { echo "$PICK"; }; role_pick_note() { echo "NOTE $1"; }
role_file() { echo "$T/no-template"; }
connect() { ( SCRIPT_DIR=$R; fresh; REL_NOTED=" "; "$@" ) 2>&1; }
connect_eval() { ( SCRIPT_DIR=$R; fresh; REL_NOTED=" "; eval "$1" ) 2>&1; }
alpha_live_tv_connect() { echo "PROVIDER-SIDE $1 $2"; }
out=$(connect relation_connect beta live-tv)
[[ "$out" == *"PROVIDER-SIDE alpha beta"* && "$out" == *"NOTE live-tv"* ]] || fail_ "no consumer-side connect: the provider's is called: $out"; pass
beta_live_tv_connect() { echo "CONSUMER-SIDE $1 $2"; return 3; }
out=$(connect relation_connect beta live-tv) && rc=0 || rc=$?
[[ "$out" == *"CONSUMER-SIDE alpha beta"* && "$out" != *PROVIDER-SIDE* && $rc == 3 ]] || fail_ "the consumer's family first, its rc passed on: $out (rc $rc)"; pass
unset -f alpha_live_tv_connect beta_live_tv_connect
out=$(connect relation_connect beta live-tv) && fail_ "no connect on either side went on: $out"
[[ "$out" == *"nothing connects beta to alpha for live-tv"* ]] || fail_ "neither side: stopped, named: $out"; pass
mkdir -p "$R/custom/services/mine"; printf 'format\t1\nwant\tlive-tv\n' > "$R/custom/services/mine/wire.tsv"
out=$(connect relation_connect mine live-tv) || fail_ "a household's own with no code to connect it stopped wire: $out"
[[ "$out" == *"your own service mine wants live-tv, which connects by calling its own API"*"left out (best effort"* ]] || fail_ "a household's own with no code: said, left out: $out"; pass
rm -r "$R/custom/services/mine"
PICK=""
# none picked while alpha, which offers it, is enabled: the pick is wrong — said, a failure, never quiet
# (13 Dec 2026: Prowlarr's FlareSolverr proxy went unconnected from 3a on, unnoticed)
out=$(connect_eval 'relation_connect beta live-tv; echo "fails=$WIRE_FAILS"')
[[ "$out" == *"FAIL beta wants a live-tv and alpha offers it, enabled — yet none was picked: nothing connected"* && "$out" == *"fails=1" ]] \
    || fail_ "an enabled offerer, none picked: a wire failure: $out"; pass
svc_enabled() { [[ " beta gamma " == *" $1 "* ]]; }   # alpha, the one offerer, off
out=$(connect relation_connect beta live-tv) || fail_ "a want with none enabled stopped: $out"
[[ -z "$out" ]] || fail_ "a want with none enabled: nothing said: $out"; pass
alpha_live_tv_disconnect() { echo "UNDO $1 $2"; }
out=$(connect relation_connect beta live-tv)
[[ "$out" == "UNDO alpha beta" ]] || fail_ "a want with none enabled, undo code there: what was connected is undone (ClamAV off: the gate off): $out"; pass
unset -f alpha_live_tv_disconnect
out=$(connect_eval 'relation_connect gamma live-tv; echo "fails=$WIRE_FAILS"')
[[ "$out" == *"FAIL gamma needs a live-tv, and none is enabled — enable one of: alpha"* && "$out" == *"fails=1" ]] || fail_ "a need with none enabled: a wire failure naming who offers it: $out"; pass
svc_enabled() { [[ " alpha beta gamma " == *" $1 "* ]]; }
PICK=alpha
role_file() { echo "$T/tmpl.json"; }; echo '{}' > "$T/tmpl.json"
role_env_missing() { echo SECRET_X; }
beta_live_tv_connect() { echo "CALLED"; }
out=$(connect_eval 'relation_connect beta live-tv; relation_connect beta live-tv')
[[ "$out" != *CALLED* && "$(grep -c 'credentials not set (SECRET_X' <<<"$out")" == 1 ]] || fail_ "credentials not made yet: said once, nothing called: $out"; pass
out=$(connect_eval 'WIRE_DRY=1; relation_connect beta live-tv')
[[ "$out" == *"PENDS alpha: live-tv previews pend on its credentials (SECRET_X)"* ]] || fail_ "a dry run says the preview pends: $out"; pass
# choose all: every enabled provider; the order: provider-side code runs after its consumer
printf 'format\t1\noffer\tindexer\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tindexer\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\noffer\tindexer\n' > "$R/services/gamma/wire.tsv"
alpha_indexer_connect() { echo "IDX $1 $2"; }; gamma_indexer_connect() { echo "IDX $1 $2"; }
role_file() { echo "$T/no-template"; }
out=$(connect relation_connect beta indexer)
[[ "$out" == *"IDX alpha beta"* && "$out" == *"IDX gamma beta"* ]] || fail_ "choose all: every enabled provider connected: $out"; pass
out=$( SCRIPT_DIR=$R; fresh; rel_load; rel_edges | grep -v '^\(alpha alpha\|beta beta\|gamma gamma\)$' | sort | paste -sd'|' - )
[[ "$out" == "beta alpha|beta gamma" ]] || fail_ "the provider's code runs after its consumer's setup: $out"; pass
svc_enabled() { [[ $1 == beta ]]; }; gamma_indexer_disconnect() { echo "UNDO $1 $2"; }
out=$(connect relation_connect beta indexer)
[[ "$out" == "UNDO gamma beta" ]] || fail_ "choose all, none enabled: each offerer with undo code undoes, the rest left: $out"; pass
svc_enabled() { [[ " alpha beta gamma " == *" $1 "* ]]; }
unset -f alpha_indexer_connect gamma_indexer_connect gamma_indexer_disconnect
unset -f role_env_missing beta_live_tv_connect

# ---- the loop (lib/wire.sh, 12b stage 4b): turns in order, each family's
#      setup, its own pairs, its done hook, then the pairs its code connects
#      for others; halts, sessions, a section, a section not enabled, blind ----
mkdir -p "$R/services/delta"
printf 'format\t1\noffer\tlive-tv\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tlive-tv\nwant\tindexer\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\noffer\tindexer\n' > "$R/services/gamma/wire.tsv"
printf 'format\t1\nwant\tindexer\n' > "$R/services/delta/wire.tsv"
ON=" alpha beta gamma delta "
svc_enabled() { [[ "$ON" == *" $1 "* ]]; }
role_pick() { echo alpha; }; role_pick_set() { ROLE_PICKED=alpha; }; role_pick_note() { :; }; role_file() { echo "$T/no-template"; }; hr() { :; }
H=" "   # the hooks that halt: SETUP-x, SESSION-x, CONN-x
log() { echo "$*"; [[ "$H" != *" $1-$2 "* ]] || wire_halt; }
alpha_wire() { log SETUP alpha; }; beta_wire() { log SETUP beta; }; gamma_wire() { log SETUP gamma; }; delta_wire() { log SETUP delta; }
beta_wire_done() { log DONE beta; }; beta_session() { log SESSION beta; }
beta_live_tv_connect() { log CONN beta "$1"; }
gamma_indexer_connect() { log IDX gamma "$2"; }; gamma_indexer_disconnect() { log UNDO gamma "$2"; }
loop() { ( SCRIPT_DIR=$R; fresh; REL_NOTED=" "; WIRE_SESSION=(); WIRE_SKIPPED=""; wire_run "$1"; echo "SKIPPED ${WIRE_SKIPPED}" ) 2>&1 | paste -sd'|' -; }
before() { [[ "$1" == *"$2"*"$3"* ]]; }   # before LOG A B — A logged, then B
out=$(loop all)
before "$out" "SETUP alpha" "SETUP beta" && before "$out" "SETUP beta" "CONN beta alpha" && before "$out" "CONN beta alpha" "DONE beta" \
    && before "$out" "SETUP delta" "SETUP gamma" && before "$out" "SETUP gamma" "IDX gamma beta" && [[ "$out" == *"IDX gamma delta"* && "$out" != *SESSION* ]] \
    || fail_ "a full run: each setup, then its own pairs, its done hook; the pairs a provider's code connects at its turn; no session where the setup ran: $out"; pass
out=$(H=" SETUP-beta " loop all)
[[ "$out" == *"SETUP beta"* && "$out" != *"CONN beta"* && "$out" != *"DONE beta"* && "$out" == *"IDX gamma beta"* ]] \
    || fail_ "a setup halts: its own code's pairs and done hook wait; another's code still connects it: $out"; pass
out=$(H=" CONN-beta " loop all)
[[ "$out" == *"CONN beta alpha"* && "$out" != *"DONE beta"* && "$out" == *"IDX gamma beta"* ]] || fail_ "a connect halts: its family's done hook waits: $out"; pass
out=$(H=" SETUP-gamma " loop all)
[[ "$out" != *IDX* ]] || fail_ "a provider's setup halts: the pairs its code connects wait: $out"; pass
out=$(loop alpha)
[[ "$out" == "SETUP alpha|SESSION beta|CONN beta alpha|SKIPPED " ]] || fail_ "wire alpha: its setup, then its pair at beta's turn, beta signed in by its session, no setup or done hook of beta's: $out"; pass
out=$(H=" SESSION-beta " loop alpha)
[[ "$out" == "SETUP alpha|SESSION beta|SKIPPED " ]] || fail_ "a session halts: the pair waits: $out"; pass
out=$(ON=" alpha beta delta " loop gamma)
[[ "$out" == "SETUP gamma|"*"UNDO gamma beta"* && "$out" == *"UNDO gamma delta"* && "$out" != *IDX* && "$out" != *SESSION* ]] \
    || fail_ "wire gamma, not enabled: its setup says so, and each consumer's want is undone at its turn by gamma's code: $out"; pass
out=$( WIRE_VERIFY=1; wire_is_blind() { [[ $1 == beta ]]; }; loop all )
[[ "$out" == *"SKIPPED beta "* && "$out" != *"SETUP beta"* && "$out" != *"CONN beta"* && "$out" == *"IDX gamma beta"* ]] \
    || fail_ "--verify: a blind family's turn skipped and listed; another's code still reads its pairs: $out"; pass
# each turn's header says where the run is: "wire: beta (2 of 4)" — the turns that show, counted first
tags=$( alpha_wire() { echo "T alpha $WIRE_TURN_TAG"; }; beta_wire() { echo "T beta $WIRE_TURN_TAG"; }
        gamma_wire() { echo "T gamma $WIRE_TURN_TAG"; }; delta_wire() { echo "T delta $WIRE_TURN_TAG"; }; loop all )
[[ "$tags" == "T alpha 1 of 4|"*"2 of 4|"*"3 of 4|"*"T gamma 4 of 4|"* ]] || fail_ "each turn knows its place, n of m: $tags"; pass
realhr=$(sed -n '/^hr() /,/^}/p' lib/common.sh)
[[ "$( eval "$realhr"; WIRE_TURN_TAG="2 of 4" hr "wire: beta")" == "── wire: beta (2 of 4) ──"* && "$( eval "$realhr"; WIRE_TURN_TAG="2 of 4" hr "doctor: x")" == "── doctor: x ──"* ]] \
    || fail_ "a wire header carries its place; no other header does"; pass
# a connect is called bare: in a condition, errexit would be off inside it (a step's failure hidden)
! grep -qE 'relation_connect [^;]*(\|\||&&)' <(declare -f wire_turn) && ! grep -qE '"\$fn"[^;]*(\|\||&&)' <(declare -f wire_turn rel_connect_one wire_session) \
    || fail_ "the loop calls setups, sessions and connects bare, never in a condition"; pass
unset -f alpha_wire beta_wire gamma_wire delta_wire beta_wire_done beta_session beta_live_tv_connect gamma_indexer_connect gamma_indexer_disconnect hr log
unset -f role_pick role_pick_set role_pick_note role_file svc_enabled

# ---- a household's own provider (12b stage 4c): its template from its own
#      folder, checked before it is used; refused: said once, left out ----
# shellcheck source=lib/roles.sh
source "$repo/lib/roles.sh"   # the real role_file and role_pick_set again (stubbed, then unset, above)
rm -rf "$R/services/delta"; mkdir -p "$R/services/alpha/provides" "$R/custom/services/mine/provides"
printf 'format\t1\noffer\tlive-tv\n' > "$R/services/alpha/wire.tsv"
printf 'format\t1\nwant\tlive-tv\n' > "$R/services/beta/wire.tsv"
printf 'format\t1\n' > "$R/services/gamma/wire.tsv"
printf 'format\t1\noffer\tlive-tv\n' > "$R/custom/services/mine/wire.tsv"
echo '{"name":"alpha"}' > "$R/services/alpha/provides/live-tv.beta.json"
svc_enabled() { [[ " beta mine " == *" $1 "* ]]; }; role_pick() { echo mine; }; role_pick_note() { :; }
state_get() { cat "$T/own-state" 2>/dev/null || true; }; state_set() { echo "$2" > "$T/own-state"; }
beta_live_tv_connect() { echo "CONNECTED $1 $2 $(role_file "$1" live-tv beta)"; }
out=$(connect_eval 'relation_connect beta live-tv; relation_connect beta live-tv; echo "fails=$WIRE_FAILS"')
[[ "$out" == *"your own service mine offers live-tv, but mine ships no live-tv template for beta"*"left without it"* && "$(grep -c 'your own service mine offers' <<<"$out")" == 1 \
   && "$out" != *CONNECTED* && "$out" == *"fails=0" ]] || fail_ "your own provider without the template the stack's ship: said once, left out, no failure: $out"; pass
echo '{"name":"mine","port":"{self.nope}"}' > "$R/custom/services/mine/provides/live-tv.beta.json"
out=$(connect_eval 'relation_connect beta live-tv; echo "fails=$WIRE_FAILS"')
[[ "$out" == *"uses placeholders that do not exist: {self.nope}"* && "$out" != *CONNECTED* && "$out" == *"fails=0" ]] || fail_ "your own provider's template with an unknown placeholder: said, left out: $out"; pass
echo '{"name":"mine","port":"{self.port}"}' > "$R/custom/services/mine/provides/live-tv.beta.json"
rm -f "$T/own-state"
out=$(connect_eval 'relation_connect beta live-tv; relation_connect beta live-tv')
[[ "$out" == *"CONNECTED mine beta $R/custom/services/mine/provides/live-tv.beta.json"* && "$(grep -c "your own service 'mine' joins live-tv — best effort" <<<"$out")" == 1 ]] \
    || fail_ "your own provider with its template: connected, from its own folder, said once: $out"; pass
[[ "$(cat "$T/own-state")" == "mine:live-tv" ]] || fail_ "said once ever: remembered"; pass
rm -rf "$R/custom/services/mine" "$R/services/alpha/provides"; rm -f "$T/own-state"
unset -f role_pick role_pick_note svc_enabled state_get state_set beta_live_tv_connect

# ---- the stack's own pairs (12b stage 3b): whose code connects, and the undo ----
own() { ( fresh; REL_NOTED=" "; "$@" ) 2>&1; }
[[ "$(own rel_code sonarr notifications apprise connect)|$(own rel_code prowlarr notifications apprise connect)|$(own rel_code lazylibrarian notifications apprise connect)" == "apprise_notifications_connect|prowlarr_notifications_connect|lazylibrarian_notifications_connect" ]] \
    || fail_ "the arrs' hub entries are made by Apprise's code; Prowlarr's and LazyLibrarian's by their own (a cycle otherwise: 12b stage 4b)"; pass
[[ "$(own rel_code bazarr notifications apprise connect)|$(own rel_code seerr media-manager radarr connect)|$(own rel_code wizarr media-server jellyfin connect)" \
   == "bazarr_notifications_connect|seerr_media_manager_connect|wizarr_media_server_connect" ]] || fail_ "an app with its own API connects from its own side"; pass
out=$(own eval 'svc_enabled() { [[ $1 == authentik ]]; }; wire_authentik_alerts() { echo ALERTS; }; relation_connect authentik notifications')
[[ "$out" == ALERTS ]] || fail_ "Apprise off: authentik's alerts still checked (its off branch turns them off): $out"; pass
out=$(own eval 'svc_enabled() { [[ $1 == sonarr ]]; }; svc_cname() { echo "$1"; }; c_state() { echo running; }; clamav_gate_set() { echo "GATE $1 $2"; }; relation_connect sonarr virus-scan')
[[ "$out" == "GATE sonarr off" ]] || fail_ "ClamAV off: the import gate switched off in the arr: $out"; pass
out=$(own eval 'svc_label() { echo lidarr; }; seerr_media_manager_connect lidarr seerr')
[[ -z "$out" ]] || fail_ "Seerr asks for films and series only — the others pass in silence (found live 28 Dec 2026: a line each, twice): $out"; pass

# every connect named in the code is one that exists (12b stage 2 left a renamed one called on an error path)
while read -r fn; do
    declare -F "$fn" >/dev/null || fail_ "the code calls $fn, which no file defines"
done < <(grep -hvE '^[[:space:]]*#' mediastack.sh lib/*.sh services/*/*.sh \
         | grep -oE '\b[a-z][a-z0-9_]*_(connect|download_client)\b' | grep -vE '^(relation|rel)_connect$' | sort -u); pass

scripts/relations-doc.sh --check || fail_ "the relations table in docs/adding-a-service.md is stale"; pass

echo "test-relations: $checks checks passed"
