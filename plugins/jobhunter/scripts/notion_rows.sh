#!/usr/bin/env bash
# Build the Notion rows of a hunt from files, so Claude never has to type them out.
#
# Usage: notion_rows.sh <ws> <cand.tsv> <screen-results.tsv> [<rejects.tsv>] > notion-rows.tsv
#   cand.tsv     id  title  company  location  url  …          (jobs/tmp/pass.tsv from prefilter.sh)
#   screen.tsv   evaluator screen output (job-evaluator screen mode; several files may be concatenated):
#                source_id hard_filter score band why flags needs_detail work_model country job_language salary apply_type
#   rejects.tsv  "id<TAB>filtered:<reason>" from prefilter.sh (optional; used only when notion.log_filtered is true)
# Output: header + one row per job to write to Notion (keys = notion-schema.md property keys):
#   source_id title company location country work_model url source apply_type language score why status found posted salary
# Side file: <ws>/jobs/tmp/stage/index-status.tsv  "id<TAB>status" for every job (feed to seen.sh status).
# Settings (jobhunter.yaml): limits.min_score (default 65) → Suggested; notion.low_match_floor (default 0)
# → scores below it are kept only in the local index (status low-match); notion.log_filtered (default false)
# → hard-filtered jobs become "Filtered" rows (except title/location drops, which are noise).
set -euo pipefail
ws="${1:-}"; cand="${2:-}"; screen="${3:-}"; rejects="${4:-/dev/null}"
[ -n "$ws" ] && [ -d "$ws" ] && [ -f "$cand" ] && [ -f "$screen" ] || { sed -n '2,18p' "$0"; exit 2; }
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
cfg="$ws/jobhunter.yaml"; [ -f "$cfg" ] || cfg=/dev/null
min="$(yget_or "$cfg" limits min_score 65)"
floor="$(yget_or "$cfg" notion low_match_floor 0)"
logf="$(yget_or "$cfg" notion log_filtered false)"
[ -f "$rejects" ] || rejects=/dev/null
mkdir -p "$ws/jobs/tmp/stage"
today="$(date +%Y-%m-%d)"

awk -F'\t' -v OFS='\t' -v min="$min" -v floor="$floor" -v logf="$logf" -v today="$today" \
    -v scr="$screen" -v rej="$rejects" -v idxout="$ws/jobs/tmp/stage/index-status.tsv" '
function src(id,   p) {
  p = id; sub(/[:-].*/, "", p)
  if (p == "li") return "LinkedIn"; if (p == "ba") return "Arbeitsagentur"; if (p == "an" || p == "ar" || p == "arbeitnow") return "Arbeitnow"
  if (p == "st") return "StepStone"; if (p == "xi") return "XING"; if (p == "in" || p == "indeed") return "Indeed"
  if (p == "gd" || p == "glassdoor") return "Glassdoor"
  if (p ~ /^(co|gh|lv|ab|ps|rc|sr|ss|wd|rss)$/) return "Company Site"
  return "Other"
}
function clean(s) { gsub(/[\t\r\n]/, " ", s); return s }
function lnk(id, u) { if (u == "" && id ~ /^li:[0-9]+$/) u = "https://www.linkedin.com/jobs/view/" substr(id, 4) "/"; return u }
BEGIN {
  while ((getline l < scr) > 0) { n = split(l, f, "\t"); if (f[1] == "") continue
    hf[f[1]] = f[2]; sc[f[1]] = f[3]; why[f[1]] = substr(clean(f[5]), 1, 160)
    wm[f[1]] = f[8]; co[f[1]] = f[9]; lg[f[1]] = f[10]; sal[f[1]] = f[11]; at[f[1]] = f[12] }
  if (logf == "true") while ((getline l < rej) > 0) { split(l, f, "\t"); if (f[1] != "") { rj[f[1]] = f[2]; rjm[f[1]] = clean(f[3]) "\t" clean(f[4]) "\t" clean(f[5]) "\t" f[6] } }
  print "source_id", "title", "company", "location", "country", "work_model", "url", "source", "apply_type", "language", "score", "why", "status", "found", "posted", "salary"
}
$1 == "" { next }
{ id = $1
  if (!(id in sc)) { print id, "pending" > idxout; pend++; next }          # not screened (yet)
  if (hf[id] != "" && hf[id] != "pass") { st = "Filtered"; w = hf[id]; ix = "filtered:" hf[id] }
  else if (sc[id] + 0 >= min) { st = "Suggested"; w = why[id]; ix = "suggested" }
  else { st = "Low Match"; w = why[id]; ix = "low-match" }
  print id, ix > idxout
  if (st == "Filtered" && logf != "true") { nf++; next }
  if (st == "Low Match" && sc[id] + 0 < floor) { local_only++; next }
  c[st]++
  print id, clean($2), clean($3), clean($4), co[id], wm[id], lnk(id, $5), src(id), at[id], lg[id], sc[id], w, st, today, "", sal[id]
}
END {
  for (id in rj) { r = rj[id]; if (r ~ /^filtered:(title|location)/) continue
    split(rjm[id], m, "\t")
    print id, m[1], m[2], m[3], "", "", lnk(id, m[4]), src(id), "", "", "", substr(r, 10), "Filtered", today, "", ""; c["Filtered"]++ }
  printf "notion rows: Suggested %d · Low Match %d · Filtered %d · index-only (below floor %d) %d · hard-filtered (not logged) %d · not screened (pending) %d\n", \
    c["Suggested"], c["Low Match"], c["Filtered"], floor, local_only, nf, pend > "/dev/stderr"
}' "$cand"
