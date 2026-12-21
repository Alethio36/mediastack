#!/usr/bin/env bash
# test-pins.sh — scripts/pins.sh, against a docker stub and a small catalogue:
#   * collect: the version on the box before (what it last ran), the pull, the
#     version now; the version as the tag only when upstream has that tag at
#     the same digest (else the line's tag kept); the digest from the
#     registry's own RepoDigest for this repository (an image tagged under two
#     repositories); a line with no tag is latest; a line already pinned is
#     pulled by its tag again (the weekly re-pin); no buildx: refused
#   * apply: each line repository:tag@digest, its indentation and the file's
#     mode kept; a line changed since collect: refused, nothing written
#   * check: lines without a digest named; all pinned: OK
#
#   scripts/test-pins.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
checks=0; pass() { checks=$((checks + 1)); }; fail_() { echo "FAIL: $*" >&2; exit 1; }
PINS=$PWD/scripts/pins.sh

D1=sha256:$(printf '1%.0s' {1..64}); D2=sha256:$(printf '2%.0s' {1..64}); D3=sha256:$(printf '3%.0s' {1..64})
D4=sha256:$(printf '4%.0s' {1..64}); DX=sha256:$(printf '9%.0s' {1..64}); OLD=sha256:$(printf 'a%.0s' {1..64})
mkdir -p "$T/repo/services/a" "$T/repo/services/b" "$T/repo/other/c" "$T/bin" "$T/pulled"
cat > "$T/repo/services/a/compose.yml" <<EOF
services:
  sonarr:
    image: lscr.io/linuxserver/sonarr:latest
  authentik-db:
      image: postgres:16
EOF
cat > "$T/repo/services/b/compose.yml" <<EOF
services:
  yapp:
    image: ghcr.io/x/y
  zapp:
    image: ghcr.io/z/z:stable@$OLD
EOF
printf 'services:\n  c:\n    image: some/draft:latest\n' > "$T/repo/other/c/compose.yml"
chmod 640 "$T/repo/services/a/compose.yml"

# docker: before a pull an image shows its old version, after it its new one;
# the registry: each repository's digest, and which version tags exist at which digest
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ "$1" = info ] && exit 0
[ "$1 $2" = "buildx version" ] && { [ -z "${NO_BUILDX:-}" ]; exit; }
ref=${!#}; key=$(printf %s "$ref" | tr '/:@' '___')
case "$1 $2" in
    "pull -q") echo "$ref" >> "$TP/pulls"; : > "$TP/pulled/$key"; exit 0 ;;
    "image inspect")
        case "$*" in
            *org.opencontainers.image.version*)
                if [ -e "$TP/pulled/$key" ]; then v=$(grep -F "$ref	" "$TP/now" | cut -f2); else v=$(grep -F "$ref	" "$TP/before" | cut -f2); fi
                [ -n "$v" ] && echo "$v" || echo "<no value>" ;;
            *RepoDigests*) grep -F "$ref	" "$TP/repodigests" | cut -f2 | tr ',' '\n' ;;
        esac ;;
    "buildx imagetools") d=$(grep -F "$ref	" "$TP/remote" | cut -f2); [ -n "$d" ] || exit 1; printf '{"digest":"%s"}\n' "$d" ;;
esac
EOF
chmod +x "$T/bin/docker"
export TP=$T PATH="$T/bin:$PATH"
printf 'lscr.io/linuxserver/sonarr:latest\t4.0.8-ls1\npostgres:16\t16.5\n' > "$T/before"
printf 'lscr.io/linuxserver/sonarr:latest\t4.0.9-ls2\npostgres:16\t16.6\nghcr.io/x/y:latest\t\nghcr.io/z/z:stable\t1.2\n' > "$T/now"
printf 'lscr.io/linuxserver/sonarr:latest\tother/mirror@%s,lscr.io/linuxserver/sonarr@%s\npostgres:16\tpostgres@%s\nghcr.io/x/y:latest\tghcr.io/x/y@%s\nghcr.io/z/z:stable\tghcr.io/z/z@%s\n' \
    "$DX" "$D1" "$D2" "$D3" "$D4" > "$T/repodigests"
printf 'lscr.io/linuxserver/sonarr:4.0.9-ls2\t%s\npostgres:16.6\t%s\nghcr.io/z/z:1.2\t%s\n' "$D1" "$DX" "$D4" > "$T/remote"
export PINS_ROOT=$T/repo

# ---- check, before: every unpinned line named; a compose file outside services/ is not the catalogue ----
out=$("$PINS" check 2>&1) && fail_ "check before pinning: fails"
[[ "$out" == *"services/a/compose.yml:3: lscr.io/linuxserver/sonarr:latest"* && "$out" == *"services/a/compose.yml:5: postgres:16"* \
   && "$out" == *"services/b/compose.yml:3: ghcr.io/x/y"* && "$out" != *"z/z"* && "$out" != *draft* ]] \
    || fail_ "check names each unpinned line, not a pinned one or a draft: $out"; pass

# ---- collect ----
NO_BUILDX=1 "$PINS" collect > /dev/null 2>"$T/err" && fail_ "no buildx: collect refused"
grep -q 'needs docker buildx' "$T/err" && [[ ! -e "$T/pulls" ]] || fail_ "no buildx: said, nothing pulled"; pass
"$PINS" collect > "$T/pins.tsv" || fail_ "collect: $(cat "$T/pins.tsv")"
row() { awk -F'\t' -v i="$1" '$3 == i' "$T/pins.tsv"; }
[[ "$(row lscr.io/linuxserver/sonarr:latest)" == $'services/a/compose.yml\t3\tlscr.io/linuxserver/sonarr:latest\tlscr.io/linuxserver/sonarr\t4.0.9-ls2\t'"$D1"$'\t4.0.8-ls1\t4.0.9-ls2' ]] \
    || fail_ "sonarr: its version as the tag (upstream has it at this digest); the digest its own repository's, not the mirror's; before and now: $(row lscr.io/linuxserver/sonarr:latest)"; pass
[[ "$(row postgres:16)" == $'services/a/compose.yml\t5\tpostgres:16\tpostgres\t16\t'"$D2"$'\t16.5\t16.6' ]] \
    || fail_ "postgres: 16.6 upstream is another digest: its line's tag kept: $(row postgres:16)"; pass
[[ "$(row ghcr.io/x/y)" == $'services/b/compose.yml\t3\tghcr.io/x/y\tghcr.io/x/y\tlatest\t'"$D3"$'\t-\t-' ]] \
    || fail_ "no tag: latest; no version: latest kept, unknown before and now: $(row ghcr.io/x/y)"; pass
[[ "$(row "ghcr.io/z/z:stable@$OLD")" == $'services/b/compose.yml\t5\tghcr.io/z/z:stable@'"$OLD"$'\tghcr.io/z/z\t1.2\t'"$D4"$'\t-\t1.2' ]] \
    || fail_ "already pinned: pulled by its tag again, the new digest: $(row "ghcr.io/z/z:stable@$OLD")"; pass
[[ "$(sort "$T/pulls" | paste -sd' ')" == "ghcr.io/x/y:latest ghcr.io/z/z:stable lscr.io/linuxserver/sonarr:latest postgres:16" ]] \
    || fail_ "each line pulled by its tag, the other folder's not: $(paste -sd' ' "$T/pulls")"; pass

# ---- apply: all or nothing ----
cp -a "$T/repo" "$T/repo.before"
sed -i 's|image: postgres:16|image: postgres:17|' "$T/repo/services/a/compose.yml"
"$PINS" apply "$T/pins.tsv" > /dev/null 2>"$T/err" && fail_ "a line changed since collect: apply refused"
grep -q "services/a/compose.yml:5 is no longer 'postgres:16'" "$T/err" && diff -q "$T/repo/services/b/compose.yml" "$T/repo.before/services/b/compose.yml" >/dev/null \
    || fail_ "a line changed since collect: said, no file written: $(cat "$T/err")"; pass
sed -i 's|image: postgres:17|image: postgres:16|' "$T/repo/services/a/compose.yml"
"$PINS" apply "$T/pins.tsv" | grep 'pins: 4 image line(s) pinned' >/dev/null || fail_ "apply: says how many"
[[ "$(cat "$T/repo/services/a/compose.yml")" == "services:
  sonarr:
    image: lscr.io/linuxserver/sonarr:4.0.9-ls2@$D1
  authentik-db:
      image: postgres:16@$D2" && "$(stat -c %a "$T/repo/services/a/compose.yml")" == 640 ]] \
    || fail_ "apply: repository:tag@digest, the indentation and the mode kept: $(cat "$T/repo/services/a/compose.yml")"; pass
grep -q "image: ghcr.io/z/z:1.2@$D4\$" "$T/repo/services/b/compose.yml" && grep -q 'image: some/draft:latest$' "$T/repo/other/c/compose.yml" \
    || fail_ "apply: a re-pin replaces the old digest; the other folder untouched"; pass

# ---- check, after ----
"$PINS" check | grep 'OK pins: 4 image lines, each pinned to a digest' >/dev/null || fail_ "check after pinning: OK"; pass

echo "OK pins: $checks checks"
