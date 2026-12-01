---
name: tailor
description: Produce a job-specific, ATS-safe CV and cover letter (plus plain-text letter and short "why us" answer) for one or more jobs, using a drafter agent, a deterministic fact check, and an independent hiring-manager reviewer agent, then render and verify the PDFs. Use for "prepare my CV for this job", "write a cover letter", "Anschreiben", "tailor", or as a step of run/apply.
model: sonnet
---

# JobHunter tailor

Read `../../reference/conventions.md` and `../../reference/writing-rules.md` (relative to this skill's base directory) and the market pack for each job's country.

Input: Notion rows, job links, application folders, or pasted JD text. Multiple jobs → process in parallel (max `limits.parallel_agents` agents at a time).

## Per job
1. **Ensure inputs**: `job.md` — if missing, first look in the description store (`bash <plugin>/scripts/jd.sh path <ws> <id>`; non-empty → build `job.md` from it with a shell command), fetch only if it isn't there (as in `/jobhunter:evaluate` step 1, then `jd.sh put` it) and `evaluation.md` (run `job-evaluator` full mode if missing). If the evaluation verdict is Skip or legitimacy is Suspicious, tell the user and stop for that job unless they confirm.
2. **Resolve document language** (conventions §1): posting language vs user level vs policy. Note the decision in `review.md`.
3. **Company brief**: `companies/<slug>.md` fresh? else `jobhunter:company-researcher` (purpose `letter`).
4. **Draft**: `jobhunter:application-drafter` with all absolute paths, the resolved language and `language.ui`. (Fallback without agents: follow the drafter's steps inline.)
5. **Review**: extract plain text with a shell command — `sed -e 's/<[^>]*>//g' cv.html | awk 'NF' > review-cv.txt` and the same for `cover-letter.html` → `review-letter.txt` — and give `jobhunter:hiring-manager-reviewer` (fresh context) the **paths** of `job.md`, `review-cv.txt`, `review-letter.txt` and the profile files, plus the output path `review-raw.md`. Never paste the JD or the drafts into the prompt.
6. **Revise**: read `review-raw.md`, apply Part A edits with Edit (skip any that would need invented content); address Part B notes; re-run `../../scripts/fact_check.sh` on both files (`--sources master-cv.md profile.yaml answers.yaml --context job.md`). Must end with OK (or only "from posting" numbers that refer to the job). Save reviewer verdict + notes + fact-check output in `review.md`.
7. **Render**: in the folder run `bash <skill base>/../../scripts/render_pdf.sh cv.html cv.pdf` and the same for `cover-letter.html` → `cover-letter.pdf`.
8. **Verify PDFs** without opening them: `render_pdf.sh` prints the page count — must be within `documents.cv_page_limit` (letter = 1 page); `grep -c '{{' cv.html cover-letter.html` must be 0; if `pdftotext` exists, `pdftotext cv.pdf - | head -5` shows selectable text in the right language. Over the limit → tighten (shorter summary, fewer bullets on old roles) and re-render. Read a PDF itself only if one of these checks fails or can't run.
9. **Upload names**: copy to `<First>_<Last>_CV_<Company>.pdf` and `<First>_<Last>_Cover_Letter_<Company>.pdf` (ASCII, no spaces; German letters could use `Anschreiben` in the name when the document language is German). If the market expects one combined file (e.g. DE "Bewerbungsunterlagen") and shareable documents exist, also build `<First>_<Last>_Application_<Company>.pdf` = letter + CV + shareable certificates (merge with the pdf skill or `qpdf`/`pdfunite` if available; otherwise skip and note).
10. **Notion**: Files = folder path, Updated; Status → `Prepared` if it was `To Apply`; Next Action "Documents ready".

## Attended hand-off
Show per job: angle (1 line), score, keywords covered/missing, honest bridges used, reviewer verdict, file links. Ask if they want changes; apply edits to the HTML, re-check facts, re-render. Any new fact the user tells you → `master-cv.md` "Confirmed additions" in the same turn. End with the one-line tip from conventions §9 (new session before `/jobhunter:apply`).
