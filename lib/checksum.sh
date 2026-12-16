#!/usr/bin/env bash
# lib/checksum.sh — checksum manifests (roadmap: Media monitoring; MVP step
# 13). The media manifest knows a file's size, time and inode, not its
# contents: a file that rots on the disk keeps all three, and its loss shows
# only when someone plays it. This keeps each file's sha256 and reads a slice
# of the library back every night, so the whole is read once a cycle
# (CHECKSUM_CYCLE_DAYS): a file whose contents changed while its size and
# time did not is corruption — doctor FAILs naming it, ops hears, nothing is
# touched. The fix is the file's copy from a backup or a fresh download.
# Sourced by the entrypoint; `manifest checksums` is the nightly run (its own
# timer, CHECKSUM_SCHEDULE).
#
# What it reads: the media root and each extra library folder with a place of
# its own (the folders the manifest walks), less CHECKSUM_SKIP. Every file,
# read as root, through one sha256sum at a time (the disk is the bottleneck,
# not the hash); for at most CHECKSUM_MAX_HOURS a night.
#
# BACKUP_ROOT/manifest/sums.tsv — one line a file, mode 600:
#   dev:inode <TAB> size <TAB> mtime <TAB> sha256 ("-": not read yet) <TAB> last read (epoch, 0: never) <TAB> path
# A file is known by its device and inode, so an arr's rename keeps its sum;
# one whose size or time changed is read again as new (an upgrade, an edit).
# Paths are absolute, a backslash and a line break escaped (\\, \n), as the
# manifest's. BACKUP_ROOT/manifest/sums-bad.tsv — the files found changed:
#   dev:inode <TAB> found (epoch) <TAB> sum before <TAB> sum now <TAB> path
# A file stays there until it is replaced (its size, time or inode change) or
# its contents are accepted (`manifest checksums accept <text>`).
#
# Each night: the new and changed files first (a first run reads the whole
# library this way, a cycle's worth a night), then the ones read longest ago,
# until a night's share of the library's bytes (its total / the cycle) is read
# or the hours are up.

SUMS_FILE=sums.tsv
SUMS_BAD_FILE=sums-bad.tsv
SUMS_NOTE_MAX=10   # files named in a message; the rest counted

sums_db()  { echo "$(manifest_dir)/$SUMS_FILE"; }
sums_bad() { echo "$(manifest_dir)/$SUMS_BAD_FILE"; }

sums_roots() { # the folders read, one a line: the media root, then each library folder of its own place — less CHECKSUM_SKIP
    local n p skip
    skip=":$(env_get CHECKSUM_SKIP):"
    { manifest_root
      while IFS=$'\t' read -r n _ p; do
          [[ -n "$n" && "$p" != - ]] && echo "$p"
      done < <(state_get "$LIB_ACTIVE")
    } | while IFS= read -r p; do
        [[ "$skip" == *":$p:"* || "$skip" == *":${p%/}:"* ]] || echo "$p"
    done
}

sums_scan() { # sums_scan OUT — dev:inode, size, mtime, path (escaped) of every file under the roots; dies on an unreadable root
    local r raw err rc=0
    raw=$(mktemp); err=$(mktemp)
    while IFS= read -r r; do
        sudo test -d "$r" || { rm -f "$raw" "$err"; die "checksums: $r is not there — its share or drive is not mounted. Nothing read; the next night tries again"; }
        # shellcheck disable=SC2024  # the temp files are ours; only find needs root
        sudo timeout -k 60 "$MANIFEST_SCAN_TIMEOUT" find "$r" -type f -printf '%D:%i\t%s\t%T@\t%p\0' >>"$raw" 2>"$err" || rc=$?
        (( rc == 0 )) || { local why; why=$(head -5 "$err"); rm -f "$raw" "$err"; die "checksums: listing $r failed (find rc=$rc) — nothing read:
$(sed 's/^/    /' <<<"$why")"; }
    done < <(sums_roots)
    sed -z -E 's/^([0-9]+:[0-9]+\t[0-9]+\t[0-9]+)\.[0-9]+/\1/; s/\\/\\\\/g; s/\n/\\n/g' "$raw" | tr '\0' '\n' > "$1"
    rm -f "$raw" "$err"
}

sums_plan() { # sums_plan DB SCAN NEWDB PICK CYCLE-DAYS -> "files bytes backlog budget" — NEWDB: DB for what is there now; PICK: tonight's files, key <TAB> path
    # shellcheck disable=SC2016  # awk program, not shell
    awk -F '\t' -v newdb="$3" -v pick="$4" -v cycle="$5" '
        function rest(n,   p, i) { p = $0; for (i = 1; i < n; i++) sub(/^[^\t]*\t/, "", p); return p }
        FILENAME == ARGV[1] { sz[$1] = $2; mt[$1] = $3; sha[$1] = $4; ck[$1] = $5; next }
        { k = $1; p = rest(4); files++; bytes += $2
          if ((k in sz) && sz[k] == $2 && mt[k] == $3 && sha[k] != "-") {
              printf "%s\t%s\t%s\t%s\t%s\t%s\n", k, $2, $3, sha[k], ck[k], p > newdb
              cand[++n] = sprintf("K\t%012d\t%s\t%s\t%s", ck[k], $2, k, p)
          } else {
              printf "%s\t%s\t%s\t-\t0\t%s\n", k, $2, $3, p > newdb
              cand[++n] = sprintf("N\t%012d\t%s\t%s\t%s", 0, $2, k, p); backlog++
          } }
        END {
            budget = int((bytes + cycle - 1) / cycle)
            for (i = 1; i <= n; i++) print cand[i] | "LC_ALL=C sort -t \"\t\" -k1,1r -k2,2n > \"" pick ".all\""
            close("LC_ALL=C sort -t \"\t\" -k1,1r -k2,2n > \"" pick ".all\"")
            got = 0
            while ((getline l < (pick ".all")) > 0) {
                split(l, f, "\t"); if (got > 0 && got >= budget) break
                p = l; for (i = 1; i < 5; i++) sub(/^[^\t]*\t/, "", p)
                print f[4] "\t" p > pick; got += f[3]
            }
            printf "%d %d %d %d\n", files, bytes, backlog, budget
        }' "$1" "$2"
    rm -f "$4.all"
}

sums_read() { # sums_read PICK RESULTS SECONDS — each picked file's sha256, as "path <TAB> sum" (escaped as the db); stops at SECONDS, keeping what was read
    local list out rec n
    list=$(mktemp); out=$(mktemp)
    while IFS=$'\t' read -r _ n; do printf '%b\0' "$n"; done < "$1" > "$list"   # the db's escapes undone: printf, a builtin
    # one sha256sum at a time over the list: the disk is the bottleneck; a hung share ends at the limit
    # shellcheck disable=SC2024  # the temp files are ours; only reading the media needs root
    sudo timeout -k 60 "$3" xargs -0 -r sha256sum -z -- < "$list" > "$out" 2>/dev/null || true   # a file gone since the scan, or the limit: what was read is kept
    while IFS= read -r -d '' rec; do
        n=${rec:66}; n=${n//\\/\\\\}; n=${n//$'\n'/\\n}
        printf '%s\t%s\n' "$n" "${rec:0:64}"
    done < "$out" > "$2"
    rm -f "$list" "$out"
}

sums_merge() { # sums_merge NEWDB PICK RESULTS BAD NOW OUTDB OUTBAD -> one line a file found changed tonight: path
    # shellcheck disable=SC2016  # awk program, not shell
    awk -F '\t' -v now="$5" -v outdb="$6" -v outbad="$7" '
        function rest(n,   p, i) { p = $0; for (i = 1; i < n; i++) sub(/^[^\t]*\t/, "", p); return p }
        FILENAME == ARGV[1] { pk[rest(2)] = $1; next }                 # PICK: path -> key
        FILENAME == ARGV[2] { p = $0; sub(/\t[^\t]*$/, "", p); if (p in pk) got[pk[p]] = $NF; next }   # RESULTS: key -> sum
        FILENAME == ARGV[3] { bad[$1] = $0; next }                      # BAD so far
        { k = $1; sha = $4; ck = $5; p = rest(6)
          if (sha == "-") delete bad[k]   # changed or new since: replaced, no longer the file found changed
          if (k in got) {
              if (sha == "-") { sha = got[k]; ck = now }
              else if (sha == got[k]) { ck = now; delete bad[k] }
              else { ck = now; if (!(k in bad)) { bad[k] = k "\t" now "\t" sha "\t" got[k] "\t" p; print p } }
          }
          keep[k] = 1
          printf "%s\t%s\t%s\t%s\t%s\t%s\n", k, $2, $3, sha, ck, p > outdb }
        END { for (k in bad) if (k in keep) print bad[k] > outbad }' \
        "$2" "$3" "$4" "$1"
}

sums_run() { # the nightly slice: list, plan, read, compare; ops told of each file found changed
    load_env; require_mounts
    local dir db bad scan newdb pick res outdb outbad now cycle hours stats found n files bytes backlog budget left
    dir=$(manifest_dir); guard_gitignored "$dir" "Manifest folder" "its checksums list your whole library"
    sudo mkdir -p "$dir"
    db=$(sums_db); bad=$(sums_bad)
    cycle=$(env_get CHECKSUM_CYCLE_DAYS); hours=$(env_get CHECKSUM_MAX_HOURS); now=$(date +%s)
    # a SMART self-test reading the media disk tonight: the two never read the same disk in one night (lib/smart.sh)
    if smart_testing_under "$(manifest_root)"; then
        info "checksums: a SMART self-test is reading the media's disk — tonight's slice waits for the next night"
        return 0
    fi
    scan=$(mktemp); newdb=$(mktemp); pick=$(mktemp); res=$(mktemp); outdb=$(mktemp); outbad=$(mktemp)
    info "checksums: listing $(sums_roots | paste -sd' ' -)"
    sums_scan "$scan"
    # shellcheck disable=SC2024  # the temp files are ours
    { sudo cat "$db" 2>/dev/null || true; } > "$res.db"   # none yet: a first night
    stats=$(sums_plan "$res.db" "$scan" "$newdb" "$pick" "$cycle")
    read -r files bytes backlog budget <<<"$stats"
    n=$(wc -l < "$pick")
    info "checksums: $files files, $(sums_bytes "$bytes"); tonight $n of them, $(sums_bytes "$budget") at most (a ${cycle}-day cycle), for at most ${hours}h"
    sums_read "$pick" "$res" $(( hours * 3600 ))
    # shellcheck disable=SC2024
    { sudo cat "$bad" 2>/dev/null || true; } > "$res.bad"
    found=$(sums_merge "$newdb" "$pick" "$res" "$res.bad" "$now" "$outdb" "$outbad")
    sudo install -m 600 "$outdb" "$db"; sudo install -m 600 "$outbad" "$bad"
    left=$(awk -F '\t' '$4 == "-" { n++ } END { print n + 0 }' "$outdb")
    ok "checksums: $(wc -l < "$res") file(s) read tonight; $left not read yet (new, changed, or a first cycle's backlog: $backlog before tonight)"
    rm -f "$scan" "$newdb" "$pick" "$res" "$res.db" "$res.bad" "$outdb" "$outbad"
    if [[ -n "$found" ]]; then
        sums_notify "$found"
        fail "checksums: $(wc -l <<<"$found") file(s) changed on the disk though their size and time did not — see: ./mediastack.sh doctor"
    fi
    return 0
}
sums_bytes() { awk -v b="$1" 'BEGIN { split("B KB MB GB TB PB", u, " "); i = 1; while (b >= 1024 && i < 6) { b /= 1024; i++ } printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i] }'; }   # sums_bytes N -> "1.5 TB"
sums_rel() { local p=$1 r; r=$(manifest_root); [[ "$p" == "$r/"* ]] && p=${p#"$r/"}; echo "$p"; }   # sums_rel PATH -> as the media root names it
sums_notify() { # sums_notify FOUND — ops: the files found changed tonight
    local n list more="" nl=$'\n'
    n=$(wc -l <<<"$1")
    list=$(head -"$SUMS_NOTE_MAX" <<<"$1" | while IFS= read -r p; do echo "• $(sums_rel "$p")"; done)
    (( n > SUMS_NOTE_MAX )) && more="$nl…and $(( n - SUMS_NOTE_MAX )) more"
    notify ops "Media changed on the disk" "$n file(s) no longer hold what they held, though their size and time are the same — a failing disk, a bad copy, bitrot:$nl$list$more${nl}Replace each from a backup or a fresh download. Detail: \`./mediastack.sh doctor\`" failure
}

sums_accept() { # sums_accept TEXT — the files found changed whose path holds TEXT: their contents now are right (read again, kept)
    load_env
    local bad db hits k p sha now tmp
    bad=$(sums_bad); db=$(sums_db); now=$(date +%s)
    hits=$({ sudo cat "$bad" 2>/dev/null || true; } | awk -F '\t' -v t="$1" 'index($5, t)')
    [[ -n "$hits" ]] || die "no file found changed has '$1' in its path (doctor lists them)"
    tmp=$(mktemp)
    # shellcheck disable=SC2024
    { sudo cat "$db" 2>/dev/null || true; } > "$tmp"
    while IFS=$'\t' read -r k _ _ _ p; do
        sha=$(printf '%b\0' "$p" | sudo xargs -0 sha256sum -z -- | tr '\0' '\n') || die "checksums: $(sums_rel "$p") could not be read"
        sha=${sha:0:64}
        awk -F '\t' -v OFS='\t' -v k="$k" -v s="$sha" -v n="$now" '$1 == k { $4 = s; $5 = n } { print }' "$tmp" > "$tmp.n" && mv "$tmp.n" "$tmp"
        ok "checksums: $(sums_rel "$p") — its contents now are kept as right"
    done <<<"$hits"
    sudo install -m 600 "$tmp" "$db"
    { sudo cat "$bad"; } | awk -F '\t' -v t="$1" '!index($5, t)' > "$tmp"
    sudo install -m 600 "$tmp" "$bad"; rm -f "$tmp"
}

sums_doctor() { # doctor: the files found changed (FAIL, each named), how far the reading has got (info)
    local db bad lines n=0 files todo oldest age cycle
    db=$(sums_db); bad=$(sums_bad); cycle=$(env_get CHECKSUM_CYCLE_DAYS)
    if [[ -z "$(env_get CHECKSUM_SCHEDULE)" ]]; then info "checksums: not read on a schedule (CHECKSUM_SCHEDULE empty) — a file that rots is found only when it is played"; return 0; fi
    systemctl is-enabled --quiet mediastack-checksums.timer 2>/dev/null \
        || warn "CHECKSUM_SCHEDULE is set but its timer is not installed — run: ./mediastack.sh apply-timer"
    sudo test -f "$db" || { info "checksums: none read yet — the first night's timer starts them ($(env_get CHECKSUM_SCHEDULE))"; return 0; }
    lines=$({ sudo cat "$bad" 2>/dev/null || true; })
    if [[ -n "$lines" ]]; then
        n=$(wc -l <<<"$lines")
        while IFS=$'\t' read -r _ when _ _ p; do
            d_fail "$(sums_rel "$p") changed on the disk (found $(date -d "@$when" +%F))" "its size and time are what they were, its contents are not: a failing disk, a bad copy, bitrot" \
                "replace it from a backup or a fresh download; if the change was yours: ./mediastack.sh manifest checksums accept '$(sums_rel "$p")'"
        done < <(head -"$SUMS_NOTE_MAX" <<<"$lines")
        (( n > SUMS_NOTE_MAX )) && warn "…and $(( n - SUMS_NOTE_MAX )) more file(s) changed on the disk: $(sums_bad)"
    fi
    read -r files todo oldest < <(sudo awk -F '\t' '{ n++; if ($4 == "-") t++; else if (!o || $5 < o) o = $5 } END { printf "%d %d %d\n", n, t, o }' "$db")
    if (( todo )); then info "checksums: $(( files - todo )) of $files file(s) read once; the rest within a ${cycle}-day cycle"
    elif (( oldest )); then
        age=$(( ( $(date +%s) - oldest ) / 86400 ))
        if (( age > cycle * 2 )); then warn "checksums: the file read longest ago was read $age days ago — twice the ${cycle}-day cycle: the nights end before their share (CHECKSUM_MAX_HOURS), or the timer does not run"
        else ok "checksums: all $files file(s) read; the longest ago $age day(s) ago (a ${cycle}-day cycle)"; fi
    fi
}
