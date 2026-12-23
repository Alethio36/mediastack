#!/usr/bin/env bash
# lib/manifest.sh — the media manifest: a scheduled, read-only snapshot of
# every file under DATA_ROOT/media, a compare that tells a real loss from arr
# churn, and `manifest find` to answer "when did X disappear?". Sourced by the
# entrypoint; relies on lib/common.sh, ts_now, notify and require_mounts at
# call time.
#
# Snapshot: BACKUP_ROOT/manifest/<ts>.tsv.gz, one record per file:
#   size <TAB> mtime <TAB> inode <TAB> path-relative-to-media-root
# An extra library folder with a place of its own (custom/libraries.ini, a
# path) is walked too, its files as <name>/… (docs/design-libraries.md, section 9).
# sorted bytewise by path and gzipped with -n, so identical trees give
# identical files. A path's backslashes and newlines are escaped (\\, \n);
# tabs are left alone because the path is the last field.
#
# Loss vs churn: a file is identified by inode+size, so an arr rename — file
# or whole folder — is a move, not a loss. A folder alerts only when it lost
# more media files than it gained: an upgrade (one out, one in) stays quiet,
# a deleted movie (1 -> 0) or season (10 -> 8) does not. Sidecars (artwork,
# NFO, subtitles) never count. A file gone from one folder and arrived in
# another with the same name and size is a move too: an arr moving a title
# onto another drive (a new inode) is not a loss. Known blind spot: an upgrade
# that also renames its folder reads as one loss in the old folder.

MANIFEST_SCAN_TIMEOUT=10800   # 3h: a hung network mount must not wedge the timer forever
MANIFEST_GUARD_MIN=25         # the % guard ignores drops smaller than this many files (small libraries)
MANIFEST_TSGLOB='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tsv.gz'
# lowercase match against the relative path; churn in these never counts as loss
MANIFEST_SIDECAR_RE='\.(nfo|jpe?g|png|webp|gif|bmp|tbn|srt|ass|ssa|sub|idx|sup|vtt|smi|lrc|txt|xml|bif|log|url|db|part|!qb|tmp)$|(^|/)sample[^/]*$|-sample\.[^/]*$'

manifest_dir()  { echo "$(env_get BACKUP_ROOT)/manifest"; }
manifest_root() { echo "$(env_get DATA_ROOT)/media"; }

manifest_list() { # snapshot file names, oldest first
    local f dir; dir=$(manifest_dir)
    # shellcheck disable=SC2231  # the glob is a constant pattern, not data
    for f in "$dir"/$MANIFEST_TSGLOB; do [[ -f "$f" ]] && basename "$f"; done
    return 0
}

guard_gitignored() { # guard_gitignored DIR WHAT WHY — a folder of private listings git must never track
    local dir="$1"
    [[ "$dir/" == "$SCRIPT_DIR/"* && -d "$SCRIPT_DIR/.git" ]] || return 0
    git -C "$SCRIPT_DIR" -c safe.directory="$SCRIPT_DIR" check-ignore -q "$dir/probe" \
        || die "$2 $dir is inside this repo but NOT gitignored — $3.
  Fix: point BACKUP_ROOT outside the repo or at a gitignored folder (default ./backups), via ./mediastack.sh configure"
}

manifest_scan() { # manifest_scan OUT.gz — dies on any unreadable path or timeout
    local root raw err rc=0
    root=$(manifest_root)
    sudo test -d "$root" || die "Media root $root does not exist — nothing to snapshot. Check DATA_ROOT in .env."
    raw=$(mktemp); err=$(mktemp)
    # shellcheck disable=SC2024  # the temp files are ours; only find needs root
    sudo timeout -k 60 "$MANIFEST_SCAN_TIMEOUT" find "$root" -type f -printf '%s\t%T@\t%i\t%P\0' >"$raw" 2>"$err" || rc=$?
    # the extra folders of their own place, as up brought them into use: missing is a failure, never a loss
    local n p
    while (( ! rc )) && IFS=$'\t' read -r n _ p; do
        [[ -n "$n" && "$p" != - ]] || continue
        root="$root, $p"
        if ! sudo test -d "$p"; then echo "library folder [$n] ($p) is not there — its share or drive is not mounted" > "$err"; rc=2; break; fi
        # shellcheck disable=SC2024  # the temp files are ours; only find needs root
        sudo timeout -k 60 "$MANIFEST_SCAN_TIMEOUT" find "$p" -type f -printf "%s\t%T@\t%i\t$n/%P\0" >>"$raw" 2>"$err" || rc=$?
    done < <(state_get "$LIB_ACTIVE")
    if (( rc )); then
        local why; why=$(head -5 "$err"); rm -f "$raw" "$err"
        (( rc == 124 )) && die "Manifest scan of $root timed out after $((MANIFEST_SCAN_TIMEOUT/3600))h — hung network mount?
  Check the share, then retry: ./mediastack.sh manifest"
        die "Manifest scan of $root failed (find rc=$rc) — a partial scan would look like lost media, so nothing was recorded.
  find said:
$(sed 's/^/    /' <<<"$why")
  Fix the permissions/share above, then retry: ./mediastack.sh manifest"
    fi
    # whole-second mtime; escape \ and newline inside paths; NUL-terminated -> lines
    sed -z -E 's/^([0-9]+\t[0-9]+)\.[0-9]+/\1/; s/\\/\\\\/g; s/\n/\\n/g' "$raw" \
        | tr '\0' '\n' | LC_ALL=C sort -t $'\t' -k4 | gzip -n > "$1"
    rm -f "$raw" "$err"
}

# manifest_compare OLD.gz NEW.gz — first line:
#   SUMMARY <old media> <new media> <gone> <arrived> <moved>
# then one line per folder with a net media-file loss, sorted by folder:
#   LOSS <folder> <net lost> <gone file names, sorted, ' | '-joined>
# Tabs inside folder/file names are shown as \t so the columns hold.
manifest_compare() {
    # stage 1: identify files by inode+size; emit per-file G(one)/A(rrived) rows
    # shellcheck disable=SC2016  # awk programs, not shell
    local rows
    rows=$(awk -v SIDE="$MANIFEST_SIDECAR_RE" -F '\t' '
        function path() { p = $0; sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "", p); return p }
        function dir(p) { return match(p, /.*\//) ? substr(p, 1, RLENGTH - 1) : "." }
        function esc(x) { gsub(/\t/, "\\t", x); return x }
        function base(p) { sub(/.*\//, "", p); return p }
        { p = path(); if (tolower(p) ~ SIDE) next; k = $3 ":" $1 }
        FILENAME == ARGV[1] { old[k] = p; osz[k] = $1; no++; next }
        { nn++
          if (k in old) { seen[k] = 1; if (old[k] != p) mv++ }
          else          { ap[++nap] = p; ak[nap] = base(p) SUBSEP $1; arr[ak[nap]]++ } }
        END {
            # one gone and one arrived with the same name and size: moved between folders (another drive, another inode)
            for (k in old) if (!(k in seen)) {
                n = base(old[k])
                if (arr[n, osz[k]] > 0) { arr[n, osz[k]]--; took[n, osz[k]]++; mv++; continue }
                printf "G\t%s\t%s\n", esc(dir(old[k])), esc(n); ng++
            }
            for (i = 1; i <= nap; i++) {
                if (took[ak[i]] > 0) { took[ak[i]]--; continue }
                printf "A\t%s\n", esc(dir(ap[i])); na++
            }
            printf "S\t%d\t%d\t%d\t%d\t%d\n", no, nn, ng, na, mv
        }' <(sudo gzip -dc "$1") <(sudo gzip -dc "$2"))
    grep '^S' <<<"$rows" | sed 's/^S/SUMMARY/'
    # stage 2: per folder (sorted), a net loss is more gone than arrived
    # shellcheck disable=SC2016
    { grep -v '^S' <<<"$rows" || true; } | LC_ALL=C sort -t $'\t' -k2,2 -k3,3 | awk -F '\t' '
        function flush() { if (cur != "" && g > a) printf "LOSS\t%s\t%d\t%s\n", cur, g - a, names }
        $2 != cur { flush(); cur = $2; g = 0; a = 0; names = "" }
        $1 == "G" { g++; names = names (names == "" ? "" : " | ") $3 }
        $1 == "A" { a++ }
        END { flush() }'
}

manifest_titles() { # LOSS lines on stdin -> unique <category>/<title> folders
    cut -f2 | awk -F/ '{ print (NF > 1 ? $1 "/" $2 : $1) }' | LC_ALL=C sort -u
}

manifest_ts_epoch() { # YYYYMMDD-HHMMSS[.tsv.gz] -> epoch seconds
    [[ "$1" =~ ^([0-9]{8})-([0-9]{2})([0-9]{2})([0-9]{2}) ]] || die "'$1' is not a manifest timestamp"
    date -d "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}:${BASH_REMATCH[3]}:${BASH_REMATCH[4]}" +%s
}

manifest_who() { # manifest_who COMPARE-OUTPUT FROM TO [titles] -> file of folder <TAB> who-sentence ('' when none)
    # who removed each losing folder (or title), from the deletion log
    # (lib/audit.sh) — empty when deletion attribution never ran on this host
    local out; out=$(mktemp)
    if [[ "${4:-}" == titles ]]; then grep '^LOSS' <<<"$1" | manifest_titles; else grep '^LOSS' <<<"$1" | cut -f2; fi \
        | audit_whodunit "$2" "$3" | while IFS=$'\t' read -r f w; do
            printf '%s\t%s\n' "$f" "$(audit_whodunit_text "$w")"
        done > "$out"
    echo "$out"
}

manifest_recycled() { # manifest_recycled COMPARE-OUTPUT [titles] -> file of folder (or title) <TAB> found <TAB> lost <TAB> a bin path
    # which lost files still sit in the arrs' recycle bin (lib/recycle.sh): an
    # arr moves what it deletes there, under its own folder layout, so a lost
    # file is matched by name; of several, the one under a folder named like
    # the lost folder wins. Empty when there is no bin
    local out idx bin n p
    out=$(mktemp); idx=$(mktemp)
    bin=$(recycle_root)
    if sudo test -d "$bin"; then
        # escaped as the manifest escapes a path (\\, \n), then a tab as compare does (\t)
        while IFS= read -r -d '' n && IFS= read -r -d '' p; do
            n=${n//\\/\\\\}; n=${n//$'\n'/\\n}; n=${n//$'\t'/\\t}
            p=${p//\\/\\\\}; p=${p//$'\n'/\\n}; p=${p//$'\t'/\\t}
            printf '%s\t%s\n' "$n" "$p"
        done < <(sudo find "$bin" -type f -printf '%f\0%P\0') > "$idx"
    fi
    # shellcheck disable=SC2016  # awk program, not shell
    grep '^LOSS' <<<"$1" | awk -F '\t' -v idxf="$idx" -v bin="$bin" -v mode="${2:-}" '
        BEGIN { while ((getline l < idxf) > 0) { t = index(l, "\t"); nm = substr(l, 1, t - 1); rel = substr(l, t + 1)
                    paths[nm] = (nm in paths) ? paths[nm] SUBSEP rel : rel } }
        { key = $2
          if (mode == "titles") { c = split($2, part, "/"); key = (c > 1) ? part[1] "/" part[2] : part[1] }
          c = split($2, part, "/"); leaf = part[c]
          m = split($4, names, " \\| ")
          for (i = 1; i <= m; i++) {
              lost[key]++
              if (!(names[i] in paths)) continue
              found[key]++
              k = split(paths[names[i]], cand, SUBSEP); pick = cand[1]
              for (j = 1; j <= k; j++) if (index(cand[j], leaf "/")) { pick = cand[j]; break }
              if (!(key in where)) where[key] = bin "/" pick
          }
          if (!(key in order)) { order[key] = ++nk; keys[nk] = key } }
        END { for (i = 1; i <= nk; i++) if (found[keys[i]] > 0) printf "%s\t%d\t%d\t%s\n", keys[i], found[keys[i]], lost[keys[i]], where[keys[i]] }' > "$out"
    rm -f "$idx"
    echo "$out"
}

manifest_report() { # manifest_report COMPARE-OUTPUT [MAX-FOLDERS [FROM TO]] — human-readable, to stdout
    local s max="${2:-0}" n who=/dev/null bin; s=$(head -1 <<<"$1")
    [[ -n "${3:-}" ]] && who=$(manifest_who "$1" "$3" "$4")
    bin=$(manifest_recycled "$1")
    local -a f; IFS=$'\t' read -r -a f <<<"$s"
    echo "media files: ${f[1]} -> ${f[2]}   (removed ${f[3]}, added ${f[4]}, renamed/moved ${f[5]})"
    if grep -q '^LOSS' <<<"$1"; then
        n=$(grep -c '^LOSS' <<<"$1")
        echo "Folders with a net loss of media files ($n):"
        # shellcheck disable=SC2016  # awk program, not shell
        grep '^LOSS' <<<"$1" | awk -F '\t' -v max="$max" -v whof="$who" -v binf="$bin" '
            BEGIN { while ((getline l < whof) > 0) { split(l, a, "\t"); w[a[1]] = a[2] }
                    while ((getline l < binf) > 0) { split(l, a, "\t"); r[a[1]] = "still in the arr recycle bin: " a[2] " of " a[3] " — " a[4] } }
            max == 0 || NR <= max { printf "  -%d  %s\n        %s\n", $3, $2, $4
                                    if ($2 in w) printf "        %s\n", w[$2]
                                    if ($2 in r) printf "        %s\n", r[$2] }'
        if (( max > 0 && n > max )); then echo "  …and $((n - max)) more"; fi
    else
        echo "No folder lost media files (upgrades and renames are not losses)."
    fi
    [[ "$who" == /dev/null ]] || rm -f "$who"
    rm -f "$bin"
}

manifest_notify_loss() { # manifest_notify_loss COMPARE-OUTPUT PREV-TS [FROM TO]
    local titles n list more="" nl=$'\n' who=/dev/null bin back=""
    titles=$(grep '^LOSS' <<<"$1" | manifest_titles)
    n=$(wc -l <<<"$titles")
    [[ -n "${3:-}" ]] && who=$(manifest_who "$1" "$3" "$4" titles)
    bin=$(manifest_recycled "$1" titles)
    # shellcheck disable=SC2016  # awk program, not shell
    list=$(head -20 <<<"$titles" | awk -F '\t' -v whof="$who" -v binf="$bin" '
        BEGIN { while ((getline l < whof) > 0) { split(l, a, "\t"); w[a[1]] = a[2] }
                while ((getline l < binf) > 0) { split(l, a, "\t"); r[a[1]] = a[2] " of " a[3] " still in the arr recycle bin" } }
        { print "• " $0 (($0 in w) ? " — " w[$0] : "") (($0 in r) ? " — " r[$0] : "") }')
    [[ -s "$bin" ]] && back="${nl}A file still in the recycle bin can be moved back into its folder; the arr finds it on its next rescan."
    [[ "$who" == /dev/null ]] || rm -f "$who"
    rm -f "$bin"
    (( n > 20 )) && more="$nl…and $((n - 20)) more"
    notify ops "Media removed" "$n title folder(s) lost media files since the manifest of $2:$nl$list$more$back${nl}Detail: \`./mediastack.sh manifest diff\`" warning
}

manifest_take() { # manifest_take [--accept]
    load_env
    # the share gone or hung: nothing to record today — an empty folder would read as every title lost. Said, never a
    # failure: doctor and the 5-minute check report the share and tell ops (the matrix, 23 Dec 2026: the unit failed,
    # and stayed failed until the next day's run)
    local why
    if [[ -n "$(env_get DATA_ROOT_ID)" ]] && ! why=$(data_root_verify); then
        warn "manifest: skipped — DATA_ROOT ($(env_get DATA_ROOT)): $(head -n1 <<<"$why") The next one runs on schedule."
        return 0
    fi
    require_mounts
    disk_watch   # first: a full disk can stop the manifest itself (lib/disk.sh)
    local dir latest new ts out cmp
    dir=$(manifest_dir); guard_gitignored "$dir" "Manifest folder" "a snapshot lists your whole library"
    sudo mkdir -p "$dir"
    info "Scanning $(manifest_root) ..."
    new=$(mktemp); manifest_scan "$new"
    latest=$(manifest_list | tail -1)
    if [[ -z "$latest" ]]; then
        info "First manifest — this is the baseline; nothing to compare yet."
    else
        # the deletion log first, so the report can say who removed what
        if [[ "$(env_get AUDIT_ENABLED)" == true ]]; then
            ( audit_extract ) || warn "the deletion log could not be brought up to date (above) — who removed what may be incomplete"
        fi
        local from now; from=$(manifest_ts_epoch "$latest"); now=$(date +%s)
        cmp=$(manifest_compare "$dir/$latest" "$new")
        local -a f; IFS=$'\t' read -r -a f <<<"$(head -1 <<<"$cmp")"
        local limit; limit=$(env_get MANIFEST_ALERT_PCT)
        # mass drop: most likely an unmounted or half-visible share — never let
        # that become the baseline the next comparison trusts. An empty root
        # after a non-empty one is always refused; otherwise the % applies once
        # the drop is big enough to matter (a small library deleting 3 movies
        # is not an outage)
        local drop=$(( f[1] - f[2] ))
        if [[ "${1:-}" != --accept ]] && (( f[1] > 0 )) \
           && (( f[2] == 0 || (drop >= MANIFEST_GUARD_MIN && drop * 100 > limit * f[1]) )); then
            local pct=$(( drop * 100 / f[1] ))
            manifest_report "$cmp" 10 "$from" "$now"
            rm -f "$new"
            notify ops "Large media drop not recorded" "Media file count fell ${pct}% (${f[1]} -> ${f[2]}), above MANIFEST_ALERT_PCT=${limit}. The snapshot was NOT kept as the new baseline."$'\n'"Share down? Fix it. Deletion intended? \`./mediastack.sh manifest --accept\`" failure
            die "Media file count fell ${pct}% (${f[1]} -> ${f[2]}) — above MANIFEST_ALERT_PCT=$limit. Snapshot NOT recorded.
  Share unmounted or half-visible? Fix it and retry: ./mediastack.sh manifest
  Deletion intended? Record it: ./mediastack.sh manifest --accept"
        fi
        manifest_report "$cmp" 50 "$from" "$now"
        grep -q '^LOSS' <<<"$cmp" && manifest_notify_loss "$cmp" "${latest%.tsv.gz}" "$from" "$now"
    fi
    ts=$(ts_now); out="$dir/$ts.tsv.gz"
    sudo install -m 600 "$new" "$out"; rm -f "$new"
    ok "Manifest recorded: $out"
    prune_manifest
    recycle_watch
}

# Keep MANIFEST_KEEP_DAYS of history; the newest snapshot (the baseline) is
# never pruned. Only ever touches timestamp-named files in manifest/.
prune_manifest() {
    local dir keep cutoff f pruned=0
    dir=$(manifest_dir); keep=$(env_get MANIFEST_KEEP_DAYS)
    cutoff=$(date -d "-$keep days" +%Y%m%d)
    local -a all; mapfile -t all < <(manifest_list)
    (( ${#all[@]} > 1 )) || return 0
    for f in "${all[@]:0:${#all[@]}-1}"; do
        [[ "${f:0:8}" < "$cutoff" ]] || continue
        sudo rm -f "${dir:?}/$f"; pruned=$((pruned+1))
    done
    ok "manifests: kept $(( ${#all[@]} - pruned )), pruned $pruned (MANIFEST_KEEP_DAYS=$keep)"
}

manifest_resolve() { # manifest_resolve <timestamp or unique prefix> -> file name
    local n; local -a hits=()
    while IFS= read -r n; do [[ "$n" == "$1"* ]] && hits+=("$n"); done < <(manifest_list)
    (( ${#hits[@]} == 1 )) && { echo "${hits[0]}"; return; }
    (( ${#hits[@]} == 0 )) && die "No manifest matches '$1'. Available: $(manifest_list | sed 's/\.tsv\.gz$//' | tail -10 | tr '\n' ' ')"
    die "'$1' matches ${#hits[@]} manifests — give more of the timestamp."
}

manifest_diff() { # manifest_diff [A [B]] — B defaults to the newest, A to the one before B
    load_env
    local dir a b; dir=$(manifest_dir)
    local -a all; mapfile -t all < <(manifest_list)
    (( ${#all[@]} >= 2 )) || die "Need at least two manifests to diff (have ${#all[@]}). Take one: ./mediastack.sh manifest"
    if [[ -n "${1:-}" ]]; then a=$(manifest_resolve "$1"); else a=${all[-2]}; fi
    if [[ -n "${2:-}" ]]; then b=$(manifest_resolve "$2"); else b=${all[-1]}; fi
    [[ "$a" != "$b" ]] || die "Both sides are $a — nothing to compare."
    hr "manifest diff ${a%.tsv.gz} -> ${b%.tsv.gz}"
    manifest_report "$(manifest_compare "$dir/$a" "$dir/$b")" 0 "$(manifest_ts_epoch "$a")" "$(manifest_ts_epoch "$b")"
}

manifest_find() { # manifest_find TEXT — first/last snapshot each matching path appears in
    load_env
    local dir f latest; dir=$(manifest_dir)
    latest=$(manifest_list | tail -1)
    [[ -n "$latest" ]] || die "No manifests yet. Take one: ./mediastack.sh manifest"
    local hits
    hits=$(for f in $(manifest_list); do
               sudo gzip -dc "$dir/$f" | cut -f4- | { grep -iF -- "$1" || true; } | sed "s/^/${f%.tsv.gz}\t/"
           done)
    [[ -n "$hits" ]] || { info "No manifest contains a path matching '$1'."; return 0; }
    echo "first seen       last seen        now      path"
    # shellcheck disable=SC2016  # awk program, not shell
    awk -F '\t' -v L="${latest%.tsv.gz}" '
        { p = $0; sub(/^[^\t]*\t/, "", p)
          if (!(p in first)) first[p] = $1
          last[p] = $1 }
        END { for (p in first) printf "%s  %s  %-7s  %s\n", first[p], last[p], (last[p] == L ? "present" : "GONE"), p }
    ' <<<"$hits" | LC_ALL=C sort -k4
}

# shellcheck disable=SC2120  # arguments arrive via main()'s registry dispatch
cmd_manifest() {
    case "${1:-}" in
        ""|--accept) args_max 1 "$@"; maint_lock manifest 0; manifest_take "$@" ;;   # a snapshot: never beside the nightly one
        --scheduled) args_max 1 "$@"   # the timer's run: it waits out a long run (an install, an update) as the backup's does —
              # a person's 2-minute wait made a busy night a failure, and ops an alarm (the matrix, 17 Dec 2026)
              maint_lock "the scheduled manifest" "$MAINT_WAIT" || {
                  notify ops "Scheduled manifest skipped" "Another run held the stack for $((MAINT_WAIT / 3600)) hours." failure
                  die "Another run held the stack for $((MAINT_WAIT / 3600)) hours — tonight's manifest is skipped."
              }
              manifest_take ;;
        diff) shift; args_max 2 "$@"; manifest_diff "$@" ;;
        find) shift; [[ $# -eq 1 && -n "$1" ]] || die "usage: manifest find <text>   (one argument; quote it if it has spaces)"
              manifest_find "$1" ;;
        checksums) shift   # read-only, hours long: no maintenance lock — an update or backup may run beside it (lib/checksum.sh)
              case "${1:-}" in
                  "") sums_run ;;
                  accept) [[ $# -eq 2 && -n "$2" ]] || die "usage: manifest checksums accept <text>   (the files found changed whose path holds it)"
                          sums_accept "$2" ;;
                  *) die "Unknown manifest checksums argument '$1' (usage: manifest checksums [accept <text>])" ;;
              esac ;;
        *) die "Unknown manifest argument '$1' (usage: manifest [--accept] | diff [A [B]] | find <text> | checksums [accept <text>])" ;;
    esac
}
