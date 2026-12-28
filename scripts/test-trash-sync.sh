#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-trash-sync.sh — `trash-sync`, run whole with every step a stub
# (scripts/coverage.sh found it run by no test, Dec 2026):
#   * no arr enabled: nothing to sync, said
#   * a sync: the gate, the profiles, provisioning, the config, each arr's
#     banner (an arr on "skip" or not answering skipped), the tunnel proven
#     before recyclarr starts (a failed fetch deletes its guide copy), the
#     image pulled, the sync; a sync that ends 0 records when and what, and
#     adds Seerr's entries that waited for the profiles
#   * a failed provision, a tunnel that cannot reach out, or a failed sync:
#     the run fails (trash_stop), no record of a sync
#   * the arrs' cache race (a 500 on a custom format just saved), alone: the
#     instance restarted (its cache read afresh — else a 409), then one
#     more sync, said, every run in the log; again on other formats: again,
#     up to TRASH_RACE_TRIES; on the same format twice, beside any other
#     error, or another 500: it fails as before
#   * --dry-run: refused with no recyclarr yet, no terminal, or a profile
#     not chosen; the preview runs from a scratch copy of the config, removed
#     after; a changed config is a change it would make; no pull, no record;
#     a preview that rendered nothing is a failure, never a clean bill
#
#   scripts/test-trash-sync.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh
set +e +E; trap - ERR   # each check reads its own status

export T
cat > "$T/stubs.sh" <<'STUBS'
LOCAL_DIR=$T/local; TRASH_LOG=$LOCAL_DIR/trash-sync.log; TRASH_STAMP=$LOCAL_DIR/trash-last-sync; TRASH_SUMMARY=$LOCAL_DIR/trash-last-summary
rec() { echo "$*" >> "$T/calls"; }
render() { :; }; repo_owned() { :; }; API_WAIT=5
trash_instances() { echo "${INSTS-radarr sonarr}"; }
wire_gate() { rec "gate $*"; }
trash_envkey() { echo "TRASH_${1^^}"; }
env_get() { case "$1" in CONFIG_ROOT) echo "$T/cfg" ;; TRASH_RADARR) echo "${P_RADARR-1080p}" ;; TRASH_SONARR) echo "${P_SONARR-skip}" ;; esac; }
sudo() { case "$1" in test) [[ -d "$3" ]] ;; cmp) cmp "${@:2}" ;; rm) rm "${@:2}"; rec "rm ${*: -1}" ;; *) rec "sudo $*" ;; esac; }
trash_profiles_ready() { rec profiles; }
trash_provision() { rec provision; [[ -z "${PROV_FAILS:-}" ]]; }
trash_gen_config() { local f=${1:-$T/cfg/recyclarr/recyclarr.yml}; rec "gen ${f##*/}"; echo "${CFG:-same}" > "$f"; }
arr_api_ready() { [[ "$1" != "${DOWN_ARR:-}" ]]; }
trash_sentinel() { rec "banner $1"; }
vpn_egress_ready() { rec "egress $1"; [[ -z "${NO_EGRESS:-}" ]]; }
DC() { rec "DC $*"; }
trash_recyclarr() { # RR_RC: its exit code; RR_LOG: what it printed (RR_RC2 / RR_LOG2: a second run's; 3, 4: the third's, fourth's)
    local n; n=$(grep -c '^recyclarr ' "$T/calls" 2>/dev/null || true); rec "recyclarr ${*:2}"
    if [[ "$n" == 0 ]]; then printf '%s\n' "${RR_LOG:-recyclarr output}" > "$1"; return "${RR_RC:-0}"; fi
    local l="RR_LOG$((n + 1))" r="RR_RC$((n + 1))"
    printf '%s\n' "${!l:-recyclarr output}" > "$1"; return "${!r:-0}"
}
trash_summarize() { echo "summary of $(( $(grep -c '^── sync' "$1" || true) + 1 )) run(s)"; }   # every run's changes: the whole log
trash_preview_summarize() { echo "${PREVIEW:-3|3 changes previewed}"; }
state_get() { echo "${SEERR_WAITS:-}"; }; svc_enabled() { [[ "$1" == seerr ]]; }; seerr_wire() { rec seerr; }
STUBS
# shellcheck disable=SC1091
source "$T/stubs.sh"
ts() { # ts [ARG...] — trash-sync as the command (CMD: trash_stop exits); rc in $rc, the screen in $T/out
    rm -rf "${T:?}/local" "${T:?}/cfg"; mkdir -p "$T/cfg/recyclarr"; echo same > "$T/cfg/recyclarr/recyclarr.yml"; : > "$T/calls"
    rc=0; ( CMD=trash-sync; cmd_trash_sync "$@" ) < /dev/null > "$T/out" 2>&1 || rc=$?
}
calls() { paste -sd'|' "$T/calls"; }

# ---- a sync ----
INSTS="" ts; [[ $rc == 0 && -z "$(calls)" ]] && grep -q 'nothing to sync' "$T/out" || fail_ "no arr enabled: nothing to sync, said (rc=$rc)"; pass
ts
[[ $rc == 0 && "$(calls)" == "gate radarr sonarr|profiles|provision|gen recyclarr.yml|banner radarr|egress recyclarr|DC pull -q recyclarr|recyclarr sync" ]] \
    || fail_ "a sync: the gate, profiles, provisioning, the config, radarr's banner (sonarr on skip), the tunnel, the pull, then the sync (rc=$rc): $(calls)"; pass
[[ -s "$TRASH_STAMP" && "$(cat "$TRASH_SUMMARY")" == "summary of 1 run(s)" && "$(cat "$TRASH_LOG")" == "recyclarr output" ]] && grep -q 'trash-sync complete' "$T/out" \
    || fail_ "a sync that ends 0: when, what and its log recorded"; pass
P_SONARR=720p DOWN_ARR=radarr ts; [[ "$(calls)" == *"gen recyclarr.yml|banner sonarr|egress"* ]] || fail_ "an arr not answering: its banner skipped, the rest go on: $(calls)"; pass
SEERR_WAITS=yes ts; [[ "$(calls)" == *"recyclarr sync|seerr" ]] || fail_ "Seerr's entries that waited for the profiles: added after a sync: $(calls)"; pass

# ---- failures: the run fails, no record ----
PROV_FAILS=1 ts; [[ $rc == 1 && "$(calls)" == "gate radarr sonarr|profiles|provision" && ! -e "$TRASH_STAMP" ]] && grep -q 'provisioning failed' "$T/out" \
    || fail_ "a failed provision: stops there (rc=$rc): $(calls)"; pass
NO_EGRESS=1 ts; [[ $rc == 1 && "$(calls)" != *recyclarr\ * && ! -e "$TRASH_STAMP" ]] || fail_ "the tunnel cannot reach out: recyclarr never starts (rc=$rc): $(calls)"; pass
RR_RC=1 SEERR_WAITS=yes ts; [[ $rc == 1 && ! -e "$TRASH_STAMP" && -s "$TRASH_LOG" && "$(calls)" != *seerr ]] && grep -q 'recyclarr sync failed' "$T/out" && grep -q 'finished with 1 failure' "$T/out" \
    || fail_ "a failed sync: the run fails, its log kept, no record of a sync, Seerr left waiting (rc=$rc): $(calls)"; pass

# ---- the arrs' cache race (500 on a custom format just saved: Radarr, and Sonarr since): one more sync, said; anything else fails as before ----
RACE="[ERR] radarr: HTTP 500: The given key '23' was not present in the dictionary.
[ERR] radarr: Request body: {\"id\":0,\"name\":\"x265 (HD)\"}"
RR_RC=1 RR_LOG="$RACE" ts
[[ $rc == 0 && "$(calls)" == *"recyclarr sync|DC restart radarr|recyclarr sync" && -s "$TRASH_STAMP" && "$(cat "$TRASH_SUMMARY")" == "summary of 2 run(s)" ]] \
    && grep -q "radarr answered 500 on custom format(s) it had just saved (x265 (HD): the arrs' cache race" "$T/out" && grep -q "The given key '23'" "$TRASH_LOG" && grep -q '^── sync 2 ' "$TRASH_LOG" \
    || fail_ "the cache race: the instance restarted (its cache read afresh), then a second sync, said by the instance it hit; both runs in the log, both summarized (found live 28 Dec 2026: the first run's changes went unsaid) (rc=$rc): $(calls)"; pass
# the instance not answering after its restart: no second sync, the sync fails (a 409 would follow otherwise: 02-library, 13 Dec 2026)
RR_RC=1 RR_LOG="$RACE" DOWN_ARR=radarr ts
[[ $rc == 1 && "$(grep -c '^recyclarr sync' "$T/calls")" == 1 && ! -e "$TRASH_STAMP" ]] && grep -q 'radarr did not answer after its restart' "$T/out" \
    || fail_ "the race, the instance not back: no second sync, it fails, said (rc=$rc): $(calls)"; pass
[[ "$(printf '%s\n' "$RACE" "[ERR] radarr-4k: HTTP 500: The given key '7' was not present in the dictionary." "$RACE" > "$T/rl"; trash_race_arrs "$T/rl" | paste -sd' ' -)" == "radarr radarr-4k" ]] \
    || fail_ "trash_race_arrs: each instance the race hit, once"; pass
RR_RC=1 RR_LOG="$RACE" RR_RC2=1 RR_LOG2="$RACE" ts
[[ $rc == 1 && ! -e "$TRASH_STAMP" && "$(grep -c '^recyclarr sync' "$T/calls")" == 2 ]] && grep -q 'recyclarr sync failed' "$T/out" && grep -q '500 again on the same custom format(s) (x265 (HD))' "$T/out" \
    || fail_ "the race twice on the same format: no third run, the sync fails, said (rc=$rc): $(calls)"; pass
# the race on another format the next time (the matrix, 16 Dec 2026: 'iT' after the first): again, and done
RACE2="[ERR] radarr: HTTP 500: The given key '34' was not present in the dictionary.
[ERR] radarr: Request body: {\"id\":0,\"name\":\"iT\",\"specifications\":[]}"
RR_RC=1 RR_LOG="$RACE" RR_RC2=1 RR_LOG2="$RACE2" ts
[[ $rc == 0 && "$(grep -c '^recyclarr sync' "$T/calls")" == 3 && -s "$TRASH_STAMP" && "$(cat "$TRASH_SUMMARY")" == "summary of 3 run(s)" ]] \
    && grep -q "(iT: the arrs' cache race" "$T/out" && grep -q '^── sync 3 ' "$TRASH_LOG" \
    || fail_ "the race on another format next time: a third sync, done, every run summarized (rc=$rc): $(calls)"; pass
# the retry's "already existed … replaced" is the first run's work: said to be expected
RR_RC=1 RR_LOG="$RACE" RR_LOG2="[WRN] radarr: 3 custom format(s) already existed in the service and were replaced by Recyclarr: a, b, c" ts
grep -q 'its first run made before the 500 — expected after a retry' "$T/out" || fail_ "after a retry, the replaced-formats warning explained: $(cat "$T/out")"; pass
RACE3=${RACE2//iT/AV1}; RACE4=${RACE2//iT/LQ}
RR_RC=1 RR_LOG="$RACE" RR_RC2=1 RR_LOG2="$RACE2" RR_RC3=1 RR_LOG3="$RACE3" RR_RC4=1 RR_LOG4="$RACE4" ts
[[ $rc == 1 && "$(grep -c '^recyclarr sync' "$T/calls")" == 4 && ! -e "$TRASH_STAMP" ]] \
    || fail_ "the race on a new format each time: $TRASH_RACE_TRIES retries at most, then it fails (rc=$rc): $(calls)"; pass
RR_RC=1 RR_LOG="$RACE
[ERR] sonarr: HTTP 401: Unauthorized" ts
[[ $rc == 1 && "$(grep -c '^recyclarr sync' "$T/calls")" == 1 ]] || fail_ "the race beside another error: no second run, it fails at once (rc=$rc): $(calls)"; pass
RR_RC=1 RR_LOG="[ERR] radarr: HTTP 500: Internal Server Error" ts
[[ $rc == 1 && "$(grep -c '^recyclarr sync' "$T/calls")" == 1 ]] || fail_ "another 500: no second run (rc=$rc): $(calls)"; pass

# ---- --dry-run ----
ts --dry-run; [[ $rc != 0 ]] && grep -q 'needs a terminal' "$T/out" || fail_ "--dry-run with no terminal: refused (recyclarr previews only on one)"; pass
rm -rf "$T/cfg"; ( CMD=trash-sync; cmd_trash_sync --dry-run ) < /dev/null > "$T/out" 2>&1; [[ $? != 0 ]] && grep -q 'not provisioned yet' "$T/out" || fail_ "--dry-run with no recyclarr yet: refused"; pass
cat > "$T/dry.sh" <<'DRY'
source "$LIB"; source "$T/stubs.sh"; CMD=trash-sync
rm -rf "$T/local" "$T/cfg"; mkdir -p "$T/cfg/recyclarr"; echo same > "$T/cfg/recyclarr/recyclarr.yml"; : > "$T/calls"
cmd_trash_sync --dry-run
DRY
dry() { printf '' | env "$@" LIB="$PWD/$lib" script -qec "bash $T/dry.sh" /dev/null 2>&1 | tr -d '\r' > "$T/out"; rc=${PIPESTATUS[1]}; }
dry X=1
[[ $rc == 0 && "$(calls)" == "gate radarr sonarr|gen recyclarr.preview.yml|banner radarr|egress recyclarr|recyclarr -t sync --preview --config /config/recyclarr.preview.yml|rm $T/cfg/recyclarr/recyclarr.preview.yml" ]] \
    || fail_ "--dry-run: no provisioning, the config into a scratch copy, the preview from it, the copy removed, no pull (rc=$rc): $(calls)"; pass
[[ ! -e "$T/local/trash-last-sync" ]] && grep -q 'recyclarr.yml unchanged' "$T/out" && grep -q '3 change(s) would be applied' "$T/out" \
    || fail_ "--dry-run: no record of a sync; the changes it would make counted: $(cat "$T/out")"; pass
dry CFG=different; grep -q 'would: install the regenerated recyclarr.yml' "$T/out" && grep -q '4 change(s) would be applied' "$T/out" || fail_ "--dry-run, a config that changed: a change it would make: $(cat "$T/out")"; pass
dry 'PREVIEW=0|FAIL'; [[ $rc == 1 ]] && grep -q "rendered no '(Preview)' blocks" "$T/out" || fail_ "--dry-run, a preview that rendered nothing: a failure, not a clean bill (rc=$rc)"; pass
dry NO_EGRESS=1; [[ $rc == 1 && "$(calls)" == *"rm $T/cfg/recyclarr/recyclarr.preview.yml" && "$(calls)" != *"recyclarr -t"* ]] || fail_ "--dry-run, no tunnel: no preview, the scratch copy removed (rc=$rc): $(calls)"; pass
dry P_RADARR=; [[ $rc == 1 && "$(calls)" == "gate radarr sonarr" ]] && grep -q 'radarr: no TRaSH profile chosen yet' "$T/out" || fail_ "--dry-run, a profile not chosen: refused before anything (rc=$rc): $(calls)"; pass

echo "OK trash-sync: $checks checks"
