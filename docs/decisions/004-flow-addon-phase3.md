# 004 · Founder Flow Add-on, Phase 3 (Dec 2026)

**Date:** Dec 12, 2026 · **Source:** "TripJunkies Flow Add-on and Content Guide" (Dec 2026), room pages and p.8 "For the AI generator" · **Follows:** [003](003-flow-addon-phase2.md) · **Gap analysis:** `qa/FLOW_ADDON_GAP_ANALYSIS.txt` §2.6–2.7, §2.9–2.10, §4

## Context

Phase 3 adds Bingo and the Scavenger Hunt to every Trip Season room (C1), Window Seat's main card + two quick cards with a rating of the day (C2), Show Your Culture's "Teach it" Learn card (C3) and an AI generator for the schedule engine's content (C4). The Game Night Live "scoring fix", the Answer card report UI, recipe cards and "My crew" scoring stay out.

## Decision

**Confirmed by the PDF**

- Bingo and the Scavenger Hunt appear in the trip, Window Seat and both at-home rooms; at-home tasks are doable at home or at a local store, trip rooms need no cooking or supplies.
- Window Seat: one main card and two quick cards a day; the main card takes a photo, a note and a 1–5 rating.
- Show Your Culture's Learn card is "Teach it": the player writes the fact.
- The generator's inputs and rules are p.8's: room, destination or culture, trip or at home, phase and day, focuses or traveler type, vibe and under-18s, group size, what each player already got; every layer of the culture; nobody gets the same kind of task twice; Family no drinking; safe, short, clear. The p.8 sample prompt is a unit test.

**Provisional (dev-docs/06 Q35–Q38)**

1. Drops (Q35): the old cadence (≈ one every 2–3 days, never day 1), now in all four rooms; Bingo and Scavenger first in a stable order, travel rooms then Speed / Photo, at home those two only; solo is honor system; opened drops keep their game, content and proofs.
2. Teach it (Q36): solo private; crew reads every posted fact; never public; first post = the Learn point once; off-app keeps the fact card.
3. Window Seat (Q37): rating on the main card, no points, editable until 12 h after the card closes, in the guide like a journal entry; quick cards are one tap, no points.
4. AI (Q38): drafts wait for admin approval; no 21+ or drinking cards from the generator; top-ups at most once per trip, kind and 6 hours.

**How it's built**

- C1 `20261213100000`: `desired_schedule_core` plans drops before the at-home early return (Quest 2 untouched); 10 at-home and travel starter Bingo / Scavenger cards.
- C2 `20261213110000`: `ws_quick` schedule items (2 per player per day, no points, answered through `answer_daily`); `ws_day_ratings` (no client grants, archive guard) through `rate_ws_day` / `my_ws_ratings`; `guide_items` adds `rating` rows; 36 starter cards per traveler type plus generic ones (night owl 18+).
- C3 `20261213120000`: learn_card variant `teach` in Show Your Culture (not off-app) dealt from `teach_prompt` content; `teach_it_entries` (no client grants, archive guard) through `post_teach_it` / `teach_it_board`; `answer_daily` refuses a tap on a Teach it card; 12 prompts.
- C4 `20261213130000`: `content_items.layer` / `task_type`; `pick_content` (now with the player) prefers a task type the player hasn't had in that kind of card and the layer the trip has seen least; `trip_private.content_gen_runs` keys every request (admin request id, or trip + kind + 6-hour window) so retries and parallel top-ups never reserve or save twice; service-only `content_gen_needs`, `content_gen_begin` / `_end`, `save_generated_content` (re-checks every item, forces `source = 'ai'`, inactive, unreviewed; same text for the same kind saved once). App: `src/lib/content-gen.ts` (context, prompt, validation), `content-gen.server.ts` (claim → `ai_reserve_server` → one call with a timeout → validate → save), the Content admin's "Write drafts with AI" and Approve, and a schedule-engine branch in `topUpContent`.
- `scrub_deleted_account` removes ratings and Teach it facts; `36_authorization` lists `my_ws_ratings` and `teach_it_board`.

## Consequences

- Spec: R-311, R-342, R-351, R-905 (dev-docs/02); Q35–Q38 (dev-docs/06).
- Tests: `55_flow_addon_phase3.test.sql`, `src/lib/content-gen*.test.ts` (mocked provider only), `e2e/flow-addon-phase3.spec.ts`; tests 19 and 36 adjusted.
- No live AI provider was configured locally: generation is verified with mocked replies, not a real model.

## Audit (Dec 12, 2026)

A Phase 1–3 audit against the founder PDF (pages 1–8), in the local app with throwaway accounts and a mocked AI provider, found and fixed:

- DEF-01 (p.4, p.8) Going on a Trip's Quest 2 had no content of its own and fell back to the Quest 1 pool, cooking and crafts included. `20261213140000` adds 12 travel Quest 2 challenges (no cooking, nothing to buy) and re-deals unopened Quest 2 cards holding another kind's content.
- DEF-02 (p.5) Window Seat's airport missions were dealt nothing (every mission was tagged for Going on a Trip only). Same migration: the missions are shared with Window Seat (the seed builder tags them both rooms), two Window Seat missions are added and empty cards that haven't closed are dealt.
- DEF-03 (p.5) Window Seat's Learn card wasn't tailored to the traveler type. Same migration: two Learn cards per type (night owl 18+), which `pick_content` already puts first.
- DEF-04 R-364 and the data model still said Pre-Flight 0–10 days.
- DEF-05 (p.1, p.6, p.7) At-home Bingo / Scavenger squares showed "{culture}". `20261213150000` tailors the squares (and quiz choices) with `tailor_text` in `my_schedule`, `crew_check` and `proof_challenge` (new `trip_private.tailor_items`).
- DEF-06 Two simultaneous taps on the same Learn / Daily / quick card gave the second one a raw duplicate-key error (no double points). `20261213160000`: `answer_daily` skips the duplicate insert and answers "You've already played this one".
- DEF-07 (Q36) The Teach it card showed the crew's facts only after the player posted, though Q36 and the server let a crew read each posted fact. `DailyPlay.tsx` now shows them before posting too.

Tests: `56_flow_addon_audit.test.sql` (16), `content-gen.test.ts` (travel Quest 2 brief, Window Seat airport missions), `e2e/flow-addon-phase3.spec.ts` (crew facts before posting). The browser, concurrency and upgrade scripts and the report live in `qa/phase1-3/` and `qa/TripJunkies_Phases_1-3_QA_Report.xlsx`. New founder questions: dev-docs/06 Q39–Q44.
