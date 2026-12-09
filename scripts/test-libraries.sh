#!/usr/bin/env bash
# test-libraries.sh — the files you write that list things (lib/ini.sh) and the
# first of them, custom/libraries.ini (lib/libraries.sh; docs/design-libraries.md,
# section 4). Strict, so a file is used whole or not at all:
#   * the grammar: sections, key = value trimmed, comments; a line that is
#     neither, a key before any section, an unknown key, a key or a section
#     twice, a bad name, an empty value, a value of the wrong type — each
#     refused with its line, every one at once, and nothing of the file read
#   * a schema that names a secret is refused (a bug): these files hold none
#   * the libraries: no file is today's layout; a folder's kind, its name not
#     a main folder's, jellyfin only on a video kind, a label only where there
#     is a library to name, a path from /, outside DATA_ROOT and the other
#     roots, one section per path; up refuses a file with a problem, listing them
#
#   scripts/test-libraries.sh     run (exit 1 on the first failed check)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/testhead.sh
source scripts/testhead.sh

# shellcheck disable=SC2034  # read by the sourced code
ENV_FILE=$T/.env; CUSTOM_DIR=$T/custom; LIBRARIES_FILE=$CUSTOM_DIR/libraries.ini
mkdir -p "$CUSTOM_DIR"
printf 'DATA_ROOT=/srv/media\nCONFIG_ROOT=/srv/config\nBACKUP_ROOT=/backups\n' > "$ENV_FILE"
lib() { printf '%s\n' "$@" > "$LIBRARIES_FILE"; }
problems() { libraries_load && echo "LOADED" || printf '%s\n' "${INI_PROBLEMS[@]}"; }   # -> every problem, or LOADED

# --- no file: today's layout
rm -f "$LIBRARIES_FILE"
libraries_load && (( ${#INI_ROWS[@]} == 0 )) || fail_ "no file: nothing to read, no problem"; pass

# --- a good file, read in order, values trimmed, comments and blanks skipped
lib '# extra folders' '' '[movies-2010s]' 'kind = movies' '  ' '[movies-nas]' '  kind=movies  ' 'path = /mnt/nas/films' \
    'jellyfin = own' 'label = Films (NAS)' '[music-flac]' 'kind = music' 'label = Lossless'
out=$(problems)
[[ "$out" != LOADED ]] && fail_ "a good file is read: $out"
libraries_load
[[ "$(ini_sections | paste -sd' ')" == "movies-2010s movies-nas music-flac" ]] || fail_ "the sections, in the file's order"; pass
[[ "$(ini_get movies-nas kind)|$(ini_get movies-nas path)|$(ini_get movies-nas label)|$(ini_get movies-2010s path)" == "movies|/mnt/nas/films|Films (NAS)|" ]] \
    || fail_ "values trimmed, the rest of the line kept, a key left out empty"; pass
lib $'[tv-2]\r' $'kind = tv\r'
[[ "$(problems)" == LOADED ]] && libraries_load && [[ "$(ini_get tv-2 kind)" == tv ]] || fail_ "a file saved with Windows line ends reads the same"; pass

# --- the grammar: every problem at once, with its line, nothing read
lib 'kind = movies' '[Movies]' 'kind = movies' '[a]' 'kind = films' 'colour = red' 'kind = tv' 'just words' \
    '[b]' 'jellyfin =' '[a]' 'kind = tv' '[c]' 'label = x' '[d]' 'kind = movies' 'jellyfin = both' 'path = /x:y'
out=$(problems)
for want in \
    "custom/libraries.ini:1: 'kind' comes before any [section]" \
    "custom/libraries.ini:2: [Movies] is not a name" \
    "custom/libraries.ini:5: [a] kind = films — want a kind of media: movies movies-4k tv" \
    "custom/libraries.ini:6: [a] has 'colour', which is not a key here (keys: jellyfin kind label path)" \
    "custom/libraries.ini:7: [a] sets 'kind' twice (line 5 too)" \
    "custom/libraries.ini:8: neither a [section], a key = value nor a # comment: just words" \
    "custom/libraries.ini:10: [b] jellyfin is empty — leave the key out instead" \
    "custom/libraries.ini:11: [a] is there twice (line 4 too)" \
    "custom/libraries.ini:9: [b] has no 'kind' — it needs one" \
    "custom/libraries.ini:13: [c] has no 'kind' — it needs one" \
    "custom/libraries.ini:17: [d] jellyfin = both — want one of: join, own" \
    "custom/libraries.ini:18: [d] path = /x:y — want a folder path, without a colon"; do
    [[ "$out" == *"$want"* ]] || fail_ "refused, with its line: '$want' — got:"$'\n'"$out"
done; pass
libraries_load || true
(( ${#INI_ROWS[@]} == 0 )) || fail_ "a file with a problem: nothing of it read"; pass
[[ "$(head -n1 <<<"$out")" == "custom/libraries.ini:1:"* && "$(tail -n1 <<<"$out")" == "custom/libraries.ini:18:"* ]] || fail_ "the problems in the file's order"; pass
[[ "$(grep -c '\[Movies\]' <<<"$out")" == 1 ]] || fail_ "a refused section is one problem, not one per key under it"; pass
out=$( (printf 'token\tsecret\toptional\tx\n' > "$T/s.tsv"; ini_load "$LIBRARIES_FILE" "$T/s.tsv") 2>&1 ) && fail_ "a schema with a secret is used"
[[ "$out" == *"'token' is a secret"* ]] || fail_ "a schema with a secret: refused as a bug: $out"; pass

# --- what the stack can do with a folder
lib '[movies]' 'kind = movies' '[other]' 'kind = tv' '[books-2]' 'kind = books' 'jellyfin = join' \
    '[tv-old]' 'kind = tv' 'label = Old' '[m1]' 'kind = movies' 'path = films' '[m2]' 'kind = movies' 'path = /srv/media/films' \
    '[m3]' 'kind = movies' 'path = /srv' '[m4]' 'kind = movies' 'path = /srv/config/x' '[m5]' 'kind = movies' 'path = /mnt/a/' \
    '[m6]' 'kind = movies' 'path = /mnt/a' '[m7]' 'kind = movies' 'path = /'
out=$(problems)
for want in \
    "[movies] is the name of a main folder (media/movies, movies)" \
    "[other] is the name of a main folder (media/other, other)" \
    "[books-2] sets jellyfin, but books is not a video kind — Jellyfin's video libraries take movies movies-4k tv tv-anime" \
    "[tv-old] sets a label, but it has no library of its own to name" \
    "[m1] path = films — want a full path, from /" \
    "[m2] path = /srv/media/films is inside DATA_ROOT — leave path out: the folder is then DATA_ROOT/media/m2" \
    "[m3] path = /srv overlaps one of the stack's folders (/srv/media)" \
    "[m4] path = /srv/config/x overlaps one of the stack's folders (/srv/config)" \
    "[m6] path = /mnt/a is [m5]'s too" \
    "[m7] path = / — want a folder of its own"; do
    [[ "$out" == *"$want"* ]] || fail_ "refused: '$want' — got:"$'\n'"$out"
done; pass
printf 'MEDIA_DIR_MOVIES=films\n' >> "$ENV_FILE"
lib '[films]' 'kind = movies' '[movies]' 'kind = movies'
out=$(problems)
[[ "$out" == *"[films] is the name of a main folder (media/films, movies)"* && "$out" != *"[movies]"* ]] \
    || fail_ "a main folder's name is its setting's: $out"; pass

# --- the README's example is a file the stack reads
awk '/^\*\*Extra library folders\*\* go in/ { f = 1; next } f && /^```/ { if (n++) exit; next } f && n' README.md > "$LIBRARIES_FILE"
[[ -s "$LIBRARIES_FILE" ]] || fail_ "the README's example of custom/libraries.ini was not found"
[[ "$(problems)" == LOADED ]] || fail_ "the README's example is refused: $(problems)"; pass

# --- up refuses a file with a problem, listing every one
lib '[a]' 'kind = films' '[b]'
out=$( (libraries_require) 2>&1 ) && fail_ "a file with problems passed up's check"
[[ "$out" == *"has 2 problem(s) — nothing was used from it"*"libraries.ini:2:"*"libraries.ini:3:"* ]] || fail_ "up lists every problem: $out"; pass

echo "test-libraries: $checks checks passed"
