#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals set here are read by the sourced libraries
# test-naming.sh — how the arrs name what they import (NAMING;
# services/_arr/arr.sh, arr_naming):
#   * an arr still naming files as it ships gets TRaSH's scheme (Lidarr:
#     renaming on, its own formats), merged into its settings and read back
#   * one already on TRaSH's, or one you changed, is left as it is: set once
#   * NAMING=keep reads nothing and changes nothing
#   * a refusal, or settings not kept, is a wire failure with the arr's words
#   * the film file starts as its folder does, then " - ": Jellyfin's rule for
#     versions of one film (an edition beside another)
#   * the migration writes NAMING=trash once; the question records an answer
#
#   scripts/test-naming.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

ENV_FILE=$T/.env; LOCAL_DIR=$T/local; STATE_DIR=$T/local/state; mkdir -p "$STATE_DIR"; : > "$ENV_FILE"
WIRE_DRY=0
ok() { echo "OK $*" >> "$T/out"; }; info() { echo "INFO $*" >> "$T/out"; }; wfail() { echo "WFAIL $*" >> "$T/out"; }
# the arr's naming settings live in $T/naming.json; a PUT replaces them unless $T/refuse or $T/ignore says otherwise
api() {
    echo "$1 $2" >> "$T/calls"
    case "$1" in
        GET) cat "$T/naming.json" ;;
        PUT) [[ -e "$T/refuse" ]] && { echo '[{"propertyName":"StandardMovieFormat","errorMessage":"Must contain title"}]'; return 1; }
             [[ -e "$T/ignore" ]] || printf '%s' "$4" > "$T/naming.json"; printf '%s' "$4" ;;
    esac
}
run() { : > "$T/out"; : > "$T/calls"; arr_naming "$1" http://arr/api/v3 key "$2"; }
shipped() { jq -c '. + {id: 1, replaceIllegalCharacters: true, colonReplacementFormat: "delete"}' <<<"$(arr_naming_set "$1" SHIPPED)"; }

# ---- Radarr as it ships: TRaSH's films ----
shipped radarr > "$T/naming.json"; run radarr radarr
[[ "$(grep -c '^PUT' "$T/calls")" == 1 ]] && arr_naming_holds "$(cat "$T/naming.json")" "$ARR_NAMING_TRASH_RADARR" \
    && grep -q "OK radarr: names new files the TRaSH way from now on" "$T/out" || fail_ "Radarr as it ships: TRaSH's scheme set, read back: $(cat "$T/out")"; pass
[[ "$(jq -r '.id, .colonReplacementFormat' "$T/naming.json" | paste -sd' ')" == "1 delete" ]] || fail_ "its other settings kept (the id, how it replaces colons)"; pass
run radarr radarr
[[ "$(grep -c '^PUT' "$T/calls")" == 0 ]] && grep -q "OK radarr: names files the TRaSH way (yours to change" "$T/out" || fail_ "set once: the next wire changes nothing: $(cat "$T/out")"; pass
jq -c '.standardMovieFormat = "{Movie Title} [{Quality Title}]"' "$T/naming.json" > "$T/n" && mv "$T/n" "$T/naming.json"; run radarr radarr
[[ "$(grep -c '^PUT' "$T/calls")" == 0 ]] && grep -q "your way (changed from how it ships) — untouched" "$T/out" || fail_ "changed by you: left as it is: $(cat "$T/out")"; pass
jq -c '.renameMovies = true' <<<"$(shipped radarr)" > "$T/naming.json"; run radarr radarr
[[ "$(grep -c '^PUT' "$T/calls")" == 0 ]] || fail_ "renaming switched on by you, formats as shipped: yours, untouched"; pass

# ---- Sonarr and Lidarr ----
shipped sonarr > "$T/naming.json"; run sonarr-anime sonarr
[[ "$(jq -r .seriesFolderFormat "$T/naming.json")" == "{Series CleanTitleWithoutYear} {(Series Year)} [tvdbid-{TvdbId}]" && "$(jq -r .seasonFolderFormat "$T/naming.json")" == "Season {season:00}" \
    && "$(jq -r .animeEpisodeFormat "$T/naming.json")" == *"{absolute:000}"* && "$(jq -r .renameEpisodes "$T/naming.json")" == true ]] \
    || fail_ "Sonarr as it ships: the series folder with its TVDB ID, seasons as 01, anime with its absolute number: $(cat "$T/naming.json")"; pass
shipped lidarr > "$T/naming.json"; run lidarr lidarr
[[ "$(jq -r .renameTracks "$T/naming.json")" == true && "$(jq -r .standardTrackFormat "$T/naming.json")" == "$(jq -r .standardTrackFormat <<<"$ARR_NAMING_SHIPPED_LIDARR")" ]] \
    && grep -q "with renaming on (its own formats" "$T/out" || fail_ "Lidarr: renaming on, its own formats kept (TRaSH has none for music): $(cat "$T/out")"; pass
: > "$T/calls"; arr_naming prowlarr http://p/api/v1 key prowlarr; [[ ! -s "$T/calls" ]] || fail_ "an app with no naming (Prowlarr): nothing asked"; pass

# ---- keep, and failures ----
shipped radarr > "$T/naming.json"; env_set NAMING keep; run radarr radarr
[[ ! -s "$T/calls" ]] && grep -q "INFO radarr: names files as it ships (NAMING=keep)" "$T/out" || fail_ "NAMING=keep: nothing read, nothing changed: $(cat "$T/calls")"; pass
env_set NAMING trash; : > "$T/refuse"; run radarr radarr; rm -f "$T/refuse"
grep -q "WFAIL radarr: refused the naming — .*Must contain title" "$T/out" && arr_naming_holds "$(cat "$T/naming.json")" "$ARR_NAMING_SHIPPED_RADARR" \
    || fail_ "refused: a failure with its words, nothing changed: $(cat "$T/out")"; pass
: > "$T/ignore"; run radarr radarr; rm -f "$T/ignore"
grep -q "WFAIL radarr: answered, but did not keep the naming" "$T/out" || fail_ "answered but not kept: a failure, never OK: $(cat "$T/out")"; pass
WIRE_DRY=1; run radarr radarr >/dev/null; WIRE_DRY=0
[[ "$(grep -c '^PUT' "$T/calls")" == 0 ]] || fail_ "a dry run changes nothing"; pass

# ---- the scheme itself ----
f=$(jq -r .standardMovieFormat <<<"$ARR_NAMING_TRASH_RADARR"); d=$(jq -r .movieFolderFormat <<<"$ARR_NAMING_TRASH_RADARR")
[[ "$d" == "{Movie CleanTitle} ({Release Year})" && "$f" == "{Movie CleanTitle} {(Release Year)} - {{Edition Tags}} "* ]] \
    || fail_ "a film's file starts as its folder, then ' - ' and its edition (Jellyfin's versions of one film), no ID after the year in the folder: $d / $f"; pass
grep -q 'arr_naming "$s"' <(declare -f arr_wire) || fail_ "wire arr sets each arr's naming"; pass

# ---- the migration and the question ----
: > "$ENV_FILE"; env_set COMPOSE_PROFILES radarr,jellyfin
: > "$T/out"; migrate_env_71_to_72; [[ "$(env_get NAMING)" == trash ]] && grep -q "INFO New: the arrs name new files the TRaSH way" "$T/out" || fail_ "the migration: NAMING=trash, said: $(cat "$T/out")"; pass
env_set NAMING keep; migrate_env_71_to_72; [[ "$(env_get NAMING)" == keep ]] || fail_ "the migration keeps an answer already written"; pass
: > "$ENV_FILE"; env_set COMPOSE_PROFILES jellyfin; : > "$T/out"; migrate_env_71_to_72; [[ ! -s "$T/out" && "$(env_get NAMING)" == trash ]] || fail_ "no arr: written, nothing said: $(cat "$T/out")"; pass
[[ "$(env_recommended NAMING)" == trash && "$(grep -c '^NAMING=' answers.example)" == 1 && "$(grep -c '^NAMING=trash$' .env.example)" == 1 ]] \
    || fail_ "NAMING: recommended trash, in answers.example and .env.example"; pass
grep -qE '^    arr_naming_question;?$' <(declare -f recyclarr_questions) || fail_ "configure asks it (the TRaSH step)"; pass

echo "OK naming: $checks checks"
