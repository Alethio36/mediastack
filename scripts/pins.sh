#!/usr/bin/env bash
# scripts/pins.sh — every image of the catalogue pinned to a digest: what
# installs run is what the repo names, and what was tested
# (docs/roadmap.md, "Versions from the repo"). The maintainer's tool, run on
# a box with Docker and the registries — the test box.
#
#   scripts/pins.sh collect > pins.tsv
#       For each image line: the version on this box now (what it last ran),
#       then a pull of the line's tag as it stands upstream, and the tag to
#       write — the image's own version when that tag exists upstream at the
#       same digest, else the line's tag — with the digest. Tab-separated,
#       one image line a row: file, line, the line's image, repository, tag,
#       digest, version before, version now.
#   scripts/pins.sh apply pins.tsv
#       Each line written as repository:tag@sha256:digest — refused, with
#       nothing written, when a line no longer says what collect read.
#   scripts/pins.sh check
#       Every image line pinned to a digest (CI).
#
# PINS_ROOT: the repository to work on (default: this one). Needs docker
# with buildx (its imagetools proves a version's tag); sudo when the user is
# not in the docker group.
set -euo pipefail
ROOT=${PINS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
die() { echo "pins: $*" >&2; exit 1; }

lines() { # file TAB line TAB image, every image line of the catalogue (services/*/compose.yml, nothing else)
    local f
    for f in "$ROOT"/services/*/compose.yml; do
        awk -v f="${f#"$ROOT"/}" '/^[[:space:]]+image:[[:space:]]/ { i = $0; sub(/^[[:space:]]+image:[[:space:]]+/, "", i); sub(/[[:space:]]+$/, "", i); print f "\t" NR "\t" i }' "$f"
    done
}
repo_of() { local i=${1%%@*}; [[ "${i##*/}" == *:* ]] && i=${i%:*}; echo "$i"; }   # the image without tag or digest
tag_of() { local i=${1%%@*}; if [[ "${i##*/}" == *:* ]]; then echo "${i##*:}"; else echo latest; fi; }

docker_() { if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }
version_of() { docker_ image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null | sed 's/<no value>//' || true; }
digest_of() { # digest_of REPO REF -> the digest REPO's registry gave for REF (its RepoDigest)
    local d
    d=$(docker_ image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$2" | awk -v r="$1" 'index($0, r "@") == 1 && !seen++ { sub(/^[^@]*@/, ""); print }')
    [[ "$d" =~ ^sha256:[0-9a-f]{64}$ ]] || die "no digest from the registry for $2 (got: ${d:-nothing})"
    echo "$d"
}
remote_digest() { docker_ buildx imagetools inspect --format '{{json .Manifest}}' "$1" 2>/dev/null | jq -r '.digest // empty' || true; }

collect() {
    docker_ buildx version >/dev/null 2>&1 || die "needs docker buildx (its imagetools proves a version's tag upstream)"
    local f n img repo tag before now digest want
    while IFS=$'\t' read -r f n img; do
        repo=$(repo_of "$img"); tag=$(tag_of "$img")
        before=$(version_of "$repo:$tag")
        docker_ pull -q "$repo:$tag" >/dev/null || die "pull failed: $repo:$tag ($f:$n)"
        digest=$(digest_of "$repo" "$repo:$tag"); now=$(version_of "$repo:$tag")
        want=$tag
        # the version as the tag, when upstream has that tag at this very digest
        if [[ -n "$now" && "$now" != "$tag" && "$now" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] \
           && [[ "$(remote_digest "$repo:$now")" == "$digest" ]]; then
            want=$now
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$f" "$n" "$img" "$repo" "$want" "$digest" "${before:--}" "${now:--}"
    done < <(lines)
}

apply() {
    local tsv=$1 f n img repo tag digest cur
    [[ -f "$tsv" ]] || die "no file $tsv"
    # every row checked before any line is written: all or nothing
    while IFS=$'\t' read -r f n img repo tag digest _; do
        [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ && -n "$repo" && -n "$tag" ]] || die "not a pins row: $f:$n"
        cur=$(awk -v n="$n" 'NR == n { i = $0; sub(/^[[:space:]]+image:[[:space:]]+/, "", i); sub(/[[:space:]]+$/, "", i); print i }' "$ROOT/$f")
        [[ "$cur" == "$img" ]] || die "$f:$n is no longer '$img' (now: '$cur') — collect again"
    done < "$tsv"
    while IFS=$'\t' read -r f n img repo tag digest _; do
        awk -v n="$n" -v v="$repo:$tag@$digest" 'NR == n { sub(/image:[[:space:]]+.*$/, "image: " v) } { print }' "$ROOT/$f" > "$ROOT/$f.pins" \
            && cat "$ROOT/$f.pins" > "$ROOT/$f" && rm -f "$ROOT/$f.pins"   # cat >: the file keeps its mode
    done < "$tsv"
    echo "pins: $(grep -c . "$tsv") image line(s) pinned"
}

check() {
    local bad
    bad=$(lines | awk -F'\t' '$3 !~ /@sha256:[0-9a-f]{64}$/ { print "  " $1 ":" $2 ": " $3 }')
    [[ -z "$bad" ]] || die "image lines without a digest — every image is pinned (scripts/pins.sh collect, then apply):
$bad"
    echo "OK pins: $(lines | grep -c .) image lines, each pinned to a digest"
}

case "${1:-}" in
    collect) collect ;;
    apply)   [[ -n "${2:-}" ]] || die "usage: scripts/pins.sh apply PINS.tsv"; apply "$2" ;;
    check)   check ;;
    *)       die "usage: scripts/pins.sh collect > pins.tsv | apply pins.tsv | check" ;;
esac
