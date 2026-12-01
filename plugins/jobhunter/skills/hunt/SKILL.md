---
name: hunt
description: Discover every new job that could fit the user's profile across LinkedIn (search sweeps, recommended collections, job-alert emails), the market pack's local sources (e.g. Bundesagentur für Arbeit, Arbeitnow, StepStone, XING) and optional extra sources; deduplicate, hard-filter, score with parallel evaluator agents, and write every scored job to Notion ("Suggested" or "Low Match"). Use for "find jobs", "search new jobs", "hunt", or as part of /jobhunter:run.
model: sonnet
---

# JobHunter hunt

Read (relative to this skill's base directory) `../../reference/conventions.md` and the market pack(s) for `profile.yaml > market.countries` (§2–§3 now; §4 is for the evaluators). Load `jobhunter.yaml`, `profile/profile.yaml`. Read the other references **only when you reach the step that needs them** and only the named sections (find line numbers with `grep -n '^## ' <file>`, then Read with offset/limit): `linkedin-playbook.md` §1–§5 before the LinkedIn sweep. You never need `evaluation.md` or `notion-schema.md` yourself — the agents read them.

**Token rules for this skill (the hunt is the most expensive workflow):** job descriptions, scout results, scores and Notion rows live in files and are handled by scripts and agents — never Read `jobs/tmp/*` or `jobs/jd/*` into this conversation, never paste a description or a list of jobs into an agent prompt (give paths), and never write Notion rows yourself (the `notion-writer` agent does). Agents reply in ≤ 5 lines; don't ask them for more.

Arguments: `--scheduled`, `--since <24h|week|month>`, `--only <source>`, free-text narrowing ("remote only", "Munich only").

## 1. Plan
- **Filters (once):** if `jobhunter.yaml` has no `filters:` block, or the block lacks one of the keys below, add only what is missing now (append; never change keys or values that exist — the user may have written them) and tell the user in one line: `title_exclude_re` = job families clearly outside `targets.titles`/synonyms that keep showing up (e.g. drivers, nurses, sales reps, software developers for a non-developer — only what is clearly irrelevant; seniority and part-time are handled by the script itself), `loc_exclude_re` = the market pack's "Pre-filter defaults" (other countries/cities) minus anything in `targets.locations`/`remote_scope`, `jd_exclude_re: ''`. Single-quoted YAML. See `templates/jobhunter.example.yaml`.
- Window: since `last_hunt_at` (min 24 h, max 30 days); first run: 7 days.
- Term list = titles + synonyms + market-pack vocabulary variants (local language, gendered forms) + skill queries. Location list = `targets.locations` + remote scope entries.
- Split sources:
  - **Browser (main thread, sequential)**: LinkedIn searches, LinkedIn collections, browser-only market sources (e.g. StepStone, XING), `extra_sites`.
  - **Agents (parallel, background)**: `jobhunter:job-scout` for API/feed sources from the market pack (e.g. Arbeitsagentur, Arbeitnow), `target_companies` ATS boards, JobSpy. Give each scout absolute paths (workspace, plugin root, market pack, jobhunter.yaml, profile.yaml), the term/location lists, window, source list, `max_details` = `limits.max_details` (default 80, split across scouts) and output file `jobs/tmp/scout-<source>.json`.
  - **Gmail**: LinkedIn job-alert emails (and any other job alert senders the market pack lists).
  - **Company watchlist** (`profile/companies.yaml`, status `active`; see `../../reference/company-sources.md`): `api`/`rss` companies → one script call; `webfetch` companies → a `job-scout` agent; `browser` companies → main thread after LinkedIn. Never re-discover careers pages during a hunt — use the recorded method.
- Attended: print the plan in one line, no confirmation needed.

## 2. Collect
0. **Workspace upgrade + index sync (cheap, once per run):**
   - `bash <plugin>/scripts/migrate.sh <ws>` (conventions §3).
   - **One-time Notion import** (only if `jobhunter.yaml > index.notion_imported_at` is missing): query all Notion rows (paginate; request only Job ID, Role, Company, Location, Job URL, Status) and feed them as TSV (`id title company location url`, status from Notion lowercased) into `seen.sh add <ws> <status>` grouped by status, so jobs the user already has in Notion are never re-suggested. Rows without a Job ID: use `notion:<page id>` as id. Then set `index.notion_imported_at`.
   - **Status sync from Notion:** query only rows edited since `last_hunt_at` (Notion "last edited time" filter) and pipe `id<TAB>status` into `seen.sh status <ws>`. Never query Notion per job.
1. Launch the scout agents first (they run while you browse); each writes its own TSV + JSON (see `job-scout`).
   Include one scout for the watchlist's `webfetch` companies (pass each entry's `careers_url`, `list_hint`, name and the `companies.title_re`/`loc_re` filters; it writes `jobs/tmp/companies-web.tsv`).
   **Company watchlist, api/rss (seconds, ~0 tokens):** build one command from all active `api`/`rss` entries and run it in the background while you browse:
   `perl <plugin>/scripts/company_jobs.pl --title-re "<companies.title_re>" --loc-re "<companies.loc_re>" --since <days since last_hunt_at, min 1, first run 30> [--search "<entry.search>" per Workday/SmartRecruiters entry — run those entries as separate calls if their search terms differ] --source "<ats>|<board>|<name>" … > jobs/tmp/companies.tsv 2> jobs/tmp/companies.log`
   Read only `companies.log` (one line per company) — not the TSV.
2. LinkedIn (read playbook §1–§5 now): session check → **snippet self-test on the first results page** (playbook §4 status line; on `EXTRACTION_BROKEN` switch to the page-text fallback and flag it in the report — never skip the sweep silently) → sweep per playbook §3 → on every results page run the playbook §4 snippet and append its TSV lines to `jobs/tmp/linkedin.tsv` (write with a shell heredoc; don't echo it back). 2–5 s pause between pages.
3. Browser-only market sources: same pattern (playbook §4, last paragraph), into `jobs/tmp/<source>.tsv`.
4. Gmail alerts: extract ids from `/jobs/view/<id>` links → append as `li:<id>` lines to `jobs/tmp/linkedin.tsv` (title/company from the email).
   **Company watchlist, browser entries:** for each, open `careers_url`, apply `list_hint`, extract job links with a playbook-§4-style snippet into `jobs/tmp/companies-browser.tsv` (ids `co:<company-slug>:<job id or URL slug>`); keep only titles/locations matching the filters.
   **Update the watchlist health** in `profile/companies.yaml` from `companies.log` and the other checks: `last_checked`, `last_result`, `failures` (reset on success, +1 on error; `>= 2` → `status: needs-research` and re-research it with `jobhunter:career-page-researcher` at the end of this run).
5. Wait for scouts. Pipeline files from here on live in `jobs/tmp/stage/` (`rm -rf jobs/tmp/stage && mkdir -p jobs/tmp/stage` first) so they are never mistaken for candidate lists. Dedup everything in one call — never by reading files or querying Notion:
   `cat jobs/tmp/*.tsv | bash <plugin>/scripts/seen.sh new <ws> > jobs/tmp/stage/new.tsv` (prints `in · already seen · same job from another source · new`).
   (Files are read in name order, so `companies*.tsv` comes before `linkedin.tsv`: when the same job is on the company site and on LinkedIn, the company-site record wins — that's the canonical employer URL per the aggregator rule. Source for these rows in Notion: `Company Site`.)
   Then record them: `bash <plugin>/scripts/seen.sh add <ws> new < jobs/tmp/stage/new.tsv`. Only `jobs/tmp/stage/new.tsv` goes on to filtering.
   **Backlog:** append jobs left unscreened by earlier hunts: `bash <plugin>/scripts/seen.sh select <ws> pending 100 >> jobs/tmp/stage/new.tsv` (their descriptions may already be in the store).

## 3. Filter & score (scripts first, LLM last)
1. **Rule pre-filter (0 tokens):** `bash <plugin>/scripts/prefilter.sh <ws> --rejects jobs/tmp/stage/rejects.tsv < jobs/tmp/stage/new.tsv > jobs/tmp/stage/pass.tsv` — drops unwanted titles, other countries, blacklisted companies, closed postings, language levels the user can't meet, too many/too few years (evaluation.md Stage 1, deterministic part). It prints one summary line; use it in the report. Record the drops right away: `bash <plugin>/scripts/seen.sh status <ws> < jobs/tmp/stage/rejects.tsv`.
2. **Descriptions for survivors flagged `nojd`** (column 7), most promising first, at most `limits.max_details` (default 80) minus what the scouts already fetched:
   - LinkedIn: detail page in the browser with the playbook §5 snippet (and its loading guard); pipe the `description` into `bash <plugin>/scripts/jd.sh put <ws> li:<id>` with a heredoc instead of keeping it in the conversation; one line per job is all you need to remember (apply type, closed, hiring team).
   - Others: WebFetch the posting with a prompt asking for the description text only, and store it the same way. One attempt per job; a host that blocks twice (Indeed, Glassdoor, Cloudflare) is skipped for the rest of the run.
   - Then re-run step 1 on the jobs that now have a description: `cut -f1-6 jobs/tmp/stage/pass.tsv | bash <plugin>/scripts/prefilter.sh <ws> --rejects jobs/tmp/stage/rejects2.tsv > jobs/tmp/stage/pass2.tsv && mv jobs/tmp/stage/pass2.tsv jobs/tmp/stage/pass.tsv` and record `rejects2.tsv` the same way (append it to `rejects.tsv`).
   - Jobs still without a description beyond the budget stay out of scoring: they get index status `pending` (step 4 does this) and are retried on the next hunt.
3. **Score** with `jobhunter:job-evaluator` agents in `screen` mode. Build the batch files with the script (no LLM writing):
   `cut -f1 jobs/tmp/stage/pass.tsv | bash <plugin>/scripts/seen.sh reposts <ws> > jobs/tmp/stage/reposts.tsv`
   then split `jobs/tmp/stage/pass.tsv` (only rows with a description, plus at most 20 `nojd` rows with promising titles) into chunks of **25** (`split -l 25`) and for each chunk `bash <plugin>/scripts/jd.sh batch <ws> 2500 --reposts jobs/tmp/stage/reposts.tsv < chunk > jobs/tmp/stage/screen-<n>.txt`. Launch up to `limits.parallel_agents` evaluators at a time; each gets the paths (batch file, profile.yaml, master-cv.md, plugin root, market pack), `language.ui` and its output path `jobs/tmp/stage/screen-<n>.out`. If `limits.screen_model` is set (e.g. `haiku`), pass it as the agent's model.
4. Join everything into Notion rows with the script: `cat jobs/tmp/stage/screen-*.out > jobs/tmp/stage/screen.out; bash <plugin>/scripts/notion_rows.sh <ws> jobs/tmp/stage/pass.tsv jobs/tmp/stage/screen.out jobs/tmp/stage/rejects.tsv > jobs/tmp/stage/notion-rows.tsv` (prints the row counts), then `bash <plugin>/scripts/seen.sh status <ws> < jobs/tmp/stage/index-status.tsv`.

## 4. Every scored job → Notion (do this IMMEDIATELY after scoring, before any further work)
The user wants to see everything that was found, not only what was applied to. Writing to Notion is therefore not optional and happens before the expensive steps, so a long or interrupted run never loses it.
1. Launch **one `jobhunter:notion-writer` agent** in mode `create` with the paths of `jobhunter.yaml`, `<plugin>/reference/notion-schema.md` and `jobs/tmp/stage/notion-rows.tsv`. It creates the rows in batches of 20–25 (Status `Suggested` when score ≥ `limits.min_score`, `Low Match` below; `Filtered` only when `notion.log_filtered` is true — the script already decided this; scores below `notion.low_match_floor` stay in the local index only), adds missing Status options, verifies the count and replies with one line. You can continue with step 5 while it runs.
2. If agents are unavailable: do the same inline, batched, reading `notion-rows.tsv` in chunks of 25 lines.

## 5. Shortlist enrichment (updates existing rows)
1. Shortlist = `Suggested` rows from this run, sorted by score, up to `limits.shortlist_size`.
2. For each: create `applications/<date>_<company>_<role>/job.md` with a shell command, not by typing the JD: a short metadata header (URL, source, Job ID, found, score, why) written with a heredoc, then `cat "$(bash <plugin>/scripts/jd.sh path <ws> <id>)" >> job.md` (**full JD verbatim**; if the store has none, write "JD not stored — fetch before tailoring"). This step is mandatory: it is what makes `/jobhunter:apply` and `/jobhunter:tailor` work without fetching the posting again.
   Run `job-evaluator` in `full` mode (parallel) only for the top `limits.full_eval_top` (default = `limits.pre_tailor_top`, 3 if unset) — those are the ones the run will prepare documents for; others keep the screen result (one line in `evaluation.md`: score, band, why, flags). A full evaluation that ends in a hard fail (e.g. "max 4 years", graduation window, C2 German) → Status `Low Match` with the reason in Why, and the next one moves up.
3. External-apply jobs: apply the aggregator rule (conventions §8) — find the employer ATS URL; note "unconfirmed at employer" if not found.
4. **Update** (never re-create) their Notion rows: write a small TSV (`source_id url legitimacy score why folder status`) with a heredoc and hand it to the `notion-writer` agent in mode `update` (Job URL if the employer URL was found, Legitimacy, refined Score/Why, Files = folder path, Updated).
5. Update `last_hunt_at`. Clean up: delete `jobs/tmp/` **only after** the notion-writer replied and `job.md` exists for every shortlisted job. Never delete `jobs/jd/` (the description store); instead run `bash <plugin>/scripts/jd.sh prune <ws> <limits.jd_keep_days, default 90>` (removes only old descriptions of jobs that were never suggested or applied to).

## 6. Report
Write `jobs/<date>-hunt.md`; attended: show in chat (in `language.ui`):
```
🔎 Hunt <date> · 412 scanned (LinkedIn 230 · Arbeitsagentur 120 · Arbeitnow 40 · StepStone 22) → 96 new → 31 passed → 14 Suggested + 17 Low Match written to Notion
 #  Score  Role — Company (City · Model · Apply)                 Why
 1   88    Data Analyst — Acme (Berlin · Hybrid · Easy Apply)     SQL+Power BI exact; gap: dbt
 …
Filtered out (rules, 0 tokens): 22 language · 18 location · 9 seniority · 14 title · … · not screened yet (next run): 40
Next: tell me the numbers to apply to (e.g. "1, 3, 5") or move them to "To Apply" in Notion.
```
Attended + the user replies with numbers → set those rows to `To Apply` and offer `/jobhunter:apply`.
