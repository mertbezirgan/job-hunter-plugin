#!/usr/bin/env bash
# JobHunter rule-based pre-filter: drops jobs that fail a hard filter BEFORE any LLM sees them
# (evaluation.md Stage 1, the deterministic part). Costs no tokens.
#
# Usage: prefilter.sh <ws> [--rejects <file>] < cand.tsv > pass.tsv
#   cand.tsv  = id  title  company  location  url  [card flags]   (the seen.sh format)
#   pass.tsv  = the same 6 columns + col 7 = prefilter flags (comma list, e.g. "nojd")
#   --rejects = write "id<TAB>filtered:<reason><TAB>title<TAB>company<TAB>location<TAB>url" for dropped jobs
#               (seen.sh status reads the first two columns)
#   stderr    = one summary line: "in N · pass N · dropped N (title N · location N · language N · …)"
#
# Rules (all case-insensitive; every rule is skipped when its setting is empty/unknown):
#   title      built in from profile.yaml > targets.seniority / employment_types (e.g. no "internship" in
#              seniority → drops Werkstudent/Praktikum/intern titles) + jobhunter.yaml > filters.title_exclude_re
#   location   jobhunter.yaml > filters.loc_exclude_re (e.g. other countries); empty location always passes
#   company    profile.yaml > targets.blacklist_companies
#   closed     description says the posting is closed
#   language   description requires German/English more than filters.language_gap (default 1) CEFR steps
#              above profile.yaml > languages
#              (sentences saying "a plus / von Vorteil / nice to have" are ignored)
#   years      description requires at least N years with N > targets.years_experience + targets.stretch_years,
#              or at most N years ("max. 4 Jahre") with N < years_experience - 1
#   jd regex   jobhunter.yaml > filters.jd_exclude_re matched in the description
# Descriptions come from the jd store (scripts/jd.sh, jobs/jd/<id>.txt). No description → flag "nojd".
# Portable: bash + POSIX awk (macOS, Linux, Windows Git Bash).
set -euo pipefail

ws="${1:-}"; [ -n "$ws" ] && [ -d "$ws" ] || { sed -n '2,24p' "$0"; exit 2; }
rejects=/dev/null; [ "${2:-}" = "--rejects" ] && rejects="${3:?--rejects needs a file}"
cfg="$ws/jobhunter.yaml"; [ -f "$cfg" ] || cfg="$ws/jobpilot.yaml"
prof="$ws/profile/profile.yaml"
[ -f "$cfg" ] || cfg=/dev/null
[ -f "$prof" ] || prof=/dev/null

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
# language level from "languages:" entries in either flow ({name: German, level: A2}) or block style
langlevel() {
  awk -v want="$1" '
    /^languages:/ { inl = 1; next } /^[^ #]/ { inl = 0 }
    inl { l = tolower($0)
      if (l ~ /^[ ]+-/) cur = ""
      if (l ~ "name:[ ]*[\"'\'']?(" want ")") cur = "x"
      if (cur == "x" && match(l, /level:[ ]*["'\'']?[abc][12]/)) { v = substr(l, RSTART, RLENGTH); print toupper(substr(v, length(v) - 1)); exit }
    }' "$prof"
}

title_re="$(yget "$cfg" filters title_exclude_re)"
loc_re="$(yget "$cfg" filters loc_exclude_re)"
jd_re="$(yget "$cfg" filters jd_exclude_re)"
gap="$(yget_or "$cfg" filters language_gap 1)"
years="$(yget "$prof" targets years_experience)"; stretch="$(yget "$prof" targets stretch_years)"
seniority="$(ylist "$prof" targets seniority)"; emp="$(ylist "$prof" targets employment_types)"
black="$(ylist "$prof" targets blacklist_companies)"
de="$(langlevel 'german|deutsch')"; en="$(langlevel 'english|englisch')"

# Built-in title exclusions derived from what the user does NOT want.
builtin=""
addb() { builtin="$builtin${builtin:+|}$1"; }
if [ -n "$seniority" ]; then
  case "|$seniority|" in *"|internship|"*|*"|intern|"*|*"|working student|"*|*"|werkstudent|"*) ;;
    *) addb 'werkstudent|working student|studentische|student assistant|praktikant|praktikum|pflichtpraktikum|internship|(^|[^a-z])intern([^a-z]|$)|abschlussarbeit|bachelorarbeit|masterarbeit|thesis|ausbildung|azubi|duales studium|dual student|minijob|aushilfe' ;; esac
  case "|$seniority|" in *"|director|"*|*"|executive|"*|*"|head|"*) ;;
    *) addb '(^|[^a-z])head of|director|direktor|vice president|(^|[^a-z])vp([^a-z]|$)|chief |(^|[^a-z])c[eft]o([^a-z]|$)|abteilungsleit|bereichsleit|filialleit|geschäftsführ' ;; esac
fi
if [ -n "$emp" ]; then
  case "|$emp|" in *"part-time"*|*"part time"*|*"teilzeit"*) ;; *) addb 'teilzeit|part-time|part time|minijob' ;; esac
fi

awk -F'\t' -v OFS='\t' -v jddir="$ws/jobs/jd" -v rej="$rejects" \
    -v BT="$builtin" -v UT="$title_re" -v LR="$loc_re" -v JR="$jd_re" -v BL="$black" \
    -v YRS="$years" -v STR="$stretch" -v DE="$de" -v EN="$en" -v GAP="$gap" '
function lv(s) { s = toupper(s); return s == "A1" ? 1 : s == "A2" ? 2 : s == "B1" ? 3 : s == "B2" ? 4 : s == "C1" ? 5 : s == "C2" ? 6 : 0 }
function safe(s) { gsub(/[^A-Za-z0-9._-]/, "_", s); return s }
function norm(s) { s = tolower(s); gsub(/[[:punct:]]+/, " ", s); s = " " s " "; gsub(/ (gmbh|ag|se|kg|ltd|inc|llc|plc|co|group) /, " ", s); gsub(/ +/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
# required CEFR level of language L (regex of its names) in description d (lowercase); 0 = not required
function reqlevel(d, L,   OTHER, PLUS, n, i, s, best, rest, p, before, after, ctx, k, cut, lvl) {
  OTHER = "english|englisch|german|deutsch|french|französisch|franz|spanish|spanisch|italian|italienisch|turkish|türkisch|dutch|niederländisch|polish|polnisch|chinese|chinesisch"
  PLUS = "plus|von vorteil|wünschenswert|wuenschenswert|nice to have|nice-to-have|advantage|vorteilhaft|preferred|bonus|desirable|ideally|idealerweise|wäre schön|is helpful|hilfreich|optional|willingness to learn|bereitschaft"
  n = split(d, sent, /[.;!?\n]+/); best = 0
  for (i = 1; i <= n; i++) { s = sent[i]
    if (s !~ L || s ~ PLUS) continue
    rest = s
    while (match(rest, L)) {
      before = substr(rest, 1, RSTART - 1); after = substr(rest, RSTART + RLENGTH); rest = after
      before = substr(before, length(before) > 40 ? length(before) - 39 : 1)
      while (match(before, OTHER)) before = substr(before, RSTART + RLENGTH)
      sub(/^.*[,(][ ]*/, "", before)
      after = substr(after, 1, 40)
      if (match(after, OTHER)) after = substr(after, 1, RSTART - 1)
      if (match(after, /,/)) after = substr(after, 1, RSTART - 1)
      ctx = before " " after
      if (ctx ~ /grundkenntnisse|grundlegend|basic|basis|elementary|first knowledge|erste kenntnisse|a1|a2|b1/) lvl = 0
      else if (ctx ~ /c2|muttersprach|native|mother tongue|first language/) lvl = 6
      else if (ctx ~ /c1|verhandlungssicher|fließend|fliessend|fluent|fluency|sehr gut|very good|excellent|exzellent|hervorragend|proficient|perfekt|perfect|business level|business-level|professional working/) lvl = 5
      else if (ctx ~ /b2|gute|good|solid|fundiert|strong/) lvl = 4
      else lvl = 0
      if (lvl > best) best = lvl
    }
  }
  return best
}
function years_min(d,   rest, m, num, ctx, best, pre) {
  best = 0; rest = d
  while (match(rest, /[0-9][0-9]? *\+? *((-|–|bis|to) *[0-9][0-9]? *)?(years|year|yrs|jahre|jahren|yıl)/)) {
    m = substr(rest, RSTART, RLENGTH); pre = substr(rest, RSTART > 30 ? RSTART - 30 : 1, RSTART > 30 ? 30 : RSTART - 1)
    ctx = substr(rest, RSTART, RLENGTH + 50); rest = substr(rest, RSTART + RLENGTH)
    if (ctx !~ /experience|erfahrung|berufserfahrung|deneyim/) continue
    if (pre ~ /(max|maximal|maximum|höchstens|up to|bis zu|no more than|not more than|less than|weniger als|unter)[ .]*$/) continue
    if (pre ~ /(over|more than|über|seit|since|for) *$/ && ctx ~ /(we|our|unser|wir) /) continue
    num = m + 0; if (num < 1 || num > 15) continue
    if (best == 0 || num < best) best = num
  }
  return best
}
function years_max(d,   rest, m, ctx) {
  rest = d
  while (match(rest, /(max\.?|maximal|maximum|maximum of|höchstens|no more than|not more than|weniger als|less than) *[0-9][0-9]? *(years|year|jahre|jahren)/)) {
    m = substr(rest, RSTART, RLENGTH); ctx = substr(rest, RSTART + RLENGTH, 45); rest = substr(rest, RSTART + RLENGTH)
    sub(/[.;\n].*$/, "", ctx)
    if (ctx ~ /experience|erfahrung|berufserfahrung/) { sub(/^[^0-9]*/, "", m); return m + 0 }
  }
  return 0
}
function drop(why) { print $1, "filtered:" why, $2, $3, $4, $5 > rej; cnt[why]++; dropped++ }
BEGIN { yrs = YRS + 0; str = STR + 0; de = lv(DE); en = lv(EN); gap = GAP + 0; if (gap < 1) gap = 1 }
$1 == "" { next }
{ n++; t = tolower($2); l = tolower($4); flags = ""
  if (BT != "" && t ~ BT) { drop("title"); next }
  if (UT != "" && t ~ tolower(UT)) { drop("title"); next }
  if (LR != "" && l != "" && l ~ tolower(LR)) { drop("location"); next }
  if (BL != "") { c = norm($3); k = split(BL, b, "|"); hit = 0; for (i = 1; i <= k; i++) if (norm(b[i]) != "" && index(" " c " ", " " norm(b[i]) " ")) hit = 1; if (hit) { drop("blacklist"); next } }
  f = jddir "/" safe($1) ".txt"; d = ""
  while ((getline line < f) > 0) d = d line "\n"
  close(f)
  if (length(d) < 300) flags = "nojd"
  else { d = tolower(d)
    if (d ~ /no longer accepting applications|nimmt keine bewerbungen mehr an|stelle ist bereits besetzt|position has been filled|stelle ist nicht mehr verfügbar/) { drop("closed"); next }
    if (de > 0) { r = reqlevel(d, "german|deutsch"); if (r - de > gap) { drop("language (German " (r == 6 ? "C2/native" : r == 5 ? "C1" : "B2") " required)"); next } else if (r - de >= 1) flags = flags (flags ? "," : "") "German " (r == 6 ? "C2" : r == 5 ? "C1" : "B2") " asked" }
    if (en > 0) { r = reqlevel(d, "english|englisch"); if (r - en > gap) { drop("language (English " (r == 6 ? "C2/native" : r == 5 ? "C1" : "B2") " required)"); next } }
    if (yrs > 0) {
      ym = years_min(d); if (ym > yrs + str) { drop("seniority (" ym "+ years required)"); next }
      yx = years_max(d); if (yx > 0 && yx < yrs - 1) { drop("seniority (max " yx " years experience)"); next }
    }
    if (JR != "" && match(d, tolower(JR))) { drop("jd (" substr(d, RSTART, RLENGTH > 40 ? 40 : RLENGTH) ")"); next }
    if (match(d, /graduat|abschluss/)) { g = substr(d, RSTART, 90); sub(/[.;\n].*$/, "", g)
      if (g ~ /(last|within|letzten|vergangenen|innerhalb|not more than|nicht länger als) *([0-9]|one|two|three|ein|zwei|drei)[a-z]* *(years|jahre|jahren|months|monate)/) flags = flags (flags ? "," : "") "graduation window" }
  }
  print $1, $2, $3, $4, $5, $6, flags; pass++
}
END {
  s = ""; for (w in cnt) { k = w; sub(/ \(.*/, "", k); agg[k] += cnt[w] }
  for (k in agg) s = s (s ? " · " : "") k " " agg[k]
  printf "in %d · pass %d · dropped %d%s\n", n, pass, dropped, (s ? " (" s ")" : "") > "/dev/stderr"
}'
