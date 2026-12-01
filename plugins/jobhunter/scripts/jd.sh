#!/usr/bin/env bash
# JobHunter job-description store: keeps every fetched job description on disk so it is never
# fetched twice and never has to travel through Claude's context or an agent prompt.
#
# Store: <workspace>/jobs/jd/<id>.txt   (id with every char outside [A-Za-z0-9._-] replaced by "_")
#
# Commands (workspace = folder containing jobhunter.yaml):
#   jd.sh put     <ws> <id> [--html] < text   store a description (atomic; --html strips tags/entities); prints chars
#   jd.sh path    <ws> <id>                  print the file path (whether or not it exists)
#   jd.sh has     <ws> < ids|cand.tsv        print "id<TAB>chars" for ids that have a stored description
#   jd.sh batch   <ws> <maxchars> [--reposts <file>] < cand.tsv
#                                            print a compact screening batch: one block per job with
#                                            header + description excerpt (start + requirements section),
#                                            at most <maxchars> chars of description per job
#   jd.sh prune   <ws> <days>                remove stored descriptions older than <days> for jobs whose
#                                            index status is seen/low-match/filtered*/skipped/pending
#                                            (suggested/applied/… and unknown jobs are always kept)
# cand.tsv = id  title  company  location  url  [extra columns ignored]
# Portable: bash + POSIX awk + BSD/GNU sed (macOS, Linux, Windows Git Bash).
set -euo pipefail

cmd="${1:-}"; ws="${2:-}"
if [ -z "$cmd" ] || [ -z "$ws" ]; then sed -n '2,20p' "$0"; exit 2; fi
[ -d "$ws" ] || { echo "workspace not found: $ws" >&2; exit 2; }
dir="$ws/jobs/jd"; mkdir -p "$dir"
safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'; }

case "$cmd" in
  put)
    id="${3:?usage: jd.sh put <ws> <id> [--html] < text}"; f="$dir/$(safe "$id").txt"; tmp="$f.tmp.$$"
    if [ "${4:-}" = "--html" ]; then
      sed -e 's/<[bB][rR][^>]*>/\
/g' -e 's/<\/[pP]>/\
/g' -e 's/<\/[lL][iI]>/\
/g' -e 's/<[lL][iI][^>]*>/- /g' -e 's/<[^>]*>//g' \
          -e 's/&nbsp;/ /g' -e 's/&amp;/\&/g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/"/g' -e "s/&#39;/'/g" \
          -e 's/&auml;/ä/g' -e 's/&ouml;/ö/g' -e 's/&uuml;/ü/g' -e 's/&szlig;/ß/g' -e 's/&Auml;/Ä/g' -e 's/&Ouml;/Ö/g' -e 's/&Uuml;/Ü/g'
    else cat; fi | tr -d '\r' | awk 'NF { blank = 0; print; next } !blank++ { print }' > "$tmp"
    mv "$tmp" "$f"
    wc -c < "$f" | tr -d ' '
    ;;

  path)
    id="${3:?usage: jd.sh path <ws> <id>}"; echo "$dir/$(safe "$id").txt"
    ;;

  has)
    while IFS="$(printf '\t')" read -r id _rest || [ -n "$id" ]; do
      [ -n "$id" ] || continue
      f="$dir/$(safe "$id").txt"; if [ -s "$f" ]; then printf '%s\t%s\n' "$id" "$(wc -c < "$f" | tr -d ' ')"; fi
    done
    ;;

  batch)
    max="${3:?usage: jd.sh batch <ws> <maxchars> [--reposts <file>] < cand.tsv}"; rep=""
    [ "${4:-}" = "--reposts" ] && rep="${5:-}"
    awk -F'\t' -v dir="$dir" -v max="$max" -v rep="$rep" '
      function safe(s) { gsub(/[^A-Za-z0-9._-]/, "_", s); return s }
      BEGIN {
        REQ = "(requirements|qualifications|what you bring|what we.re looking for|your profile|you have|who you are|must have|skills|anforderungen|ihr profil|dein profil|das bringst du mit|was du mitbringst|was sie mitbringen|qualifikation|voraussetzungen|aranan nitelikler|gereksinimler)"
        if (rep != "") while ((getline l < rep) > 0) { split(l, r, "\t"); rp[r[1]] = r[2] }
      }
      $1 == "" { next }
      { f = dir "/" safe($1) ".txt"; text = ""; n = 0
        while ((getline l < f) > 0) { gsub(/[ \t]+/, " ", l); if (l == "" || l == " ") continue; line[++n] = l; text = text l "\n" }
        close(f)
        hdr = "=== " $1 " | " $2 " | " $3 " | " $4
        if (($1 in rp) && rp[$1] > 1) hdr = hdr " | reposts=" rp[$1]
        if ($7 != "") hdr = hdr " | flags=" $7; else if ($6 != "") hdr = hdr " | card=" $6
        print hdr
        if (n == 0) { print "[no description]"; next }
        if (length(text) <= max) { printf "%s", text; next }
        head = int(max * 0.3); if (head > 700) head = 700
        start = 0
        for (i = 1; i <= n; i++) if (tolower(line[i]) ~ REQ && length(line[i]) < 120) { start = i; break }
        if (start == 0) { print substr(text, 1, max) " […]"; next }
        pre = ""; for (i = 1; i < start; i++) pre = pre line[i] "\n"
        req = ""; for (i = start; i <= n; i++) req = req line[i] "\n"
        if (length(pre) > head) pre = substr(pre, 1, head) " […]\n"
        rest = max - length(pre); if (rest < 400) rest = 400
        if (length(req) > rest) req = substr(req, 1, rest) " […]\n"
        printf "%s%s", pre, req
      }'
    ;;

  prune)
    days="${3:?usage: jd.sh prune <ws> <days>}"; idx="$ws/jobs/seen.tsv"
    [ "$days" -gt 0 ] 2>/dev/null || exit 0
    [ -f "$idx" ] || exit 0
    drop="$(mktemp)"; trap 'rm -f "$drop"' EXIT
    # only descriptions of jobs the index knows with a throw-away status; unknown ids are kept
    awk -F'\t' '$5 ~ /^(seen|new|low-match|filtered.*|skipped|pending)$/ { id = $1; gsub(/[^A-Za-z0-9._-]/, "_", id); print id ".txt" }' "$idx" | sort -u > "$drop"
    n=0
    while IFS= read -r b; do
      rm -f "$dir/$b"; n=$((n + 1))
    done < <(find "$dir" -name '*.txt' -type f -mtime +"$days" -exec basename {} \; | sort | comm -12 - "$drop")
    [ "$n" -eq 0 ] || echo "pruned $n old job descriptions (jobs that were not suggested or applied to)"
    exit 0
    ;;

  *) echo "unknown command: $cmd" >&2; exit 2 ;;
esac
