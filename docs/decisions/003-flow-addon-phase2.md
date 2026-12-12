# 003 · Founder Flow Add-on, Phase 2 (Dec 2026)

**Date:** Dec 12, 2026 · **Source:** "TripJunkies Flow Add-on and Content Guide" (Dec 2026) · **Follows:** [002](002-flow-addon-phase1.md) · **Gap analysis:** `qa/FLOW_ADDON_GAP_ANALYSIS.txt` §2.3–2.5, §2.8, §2.11–2.12, §3.2–3.4

## Context

Phase 2 adds the three pieces of the add-on that need new game logic: the Pre-Flight Answer card (B1), Quest 1 when there is no call night and Quest 2 for at-home crews (B2), and crown ties settled by live rock-paper-scissors (B3). Game Night Live's unspecified "scoring fix", Bingo / Scavenger Hunt for every room, Window Seat quick cards and ratings, "teach it" Learn cards, recipe cards, "My crew" scoring and the AI content engine stay out.

## Decision

**Confirmed by the PDF**

- Answer card: a question of the day, a different one per person if doable (else the same, the post-first rule keeping it fair); the crew's answers are visible only after you post; heart and laugh reactions; answering earns the points; the most-reacted answer of the day gets about +2.
- With a 1-day Pre-Flight there is no call night and Quest 1 is presented at the finale (call nights need 2+ days, Phase 1).
- At-home Quest 2 is bigger and presented at the game night; it can be cooked, made or performed. Trip rooms: no cooking or supplies.
- Crown tie: rock, paper, scissors, best of three, live at the game night; the Captain taps the winner.

**Provisional (dev-docs/06 Q32–Q34)**

1. Answer card points: **1** for posting, **+2** to each joint top answer with at least one reaction from someone else; one reaction per person per answer, changeable until the day closes; solo players see only their own; Pre-Flight only; no Answer cards in off-app play.
2. Quest 1 without a call night is also given on 2+ day Pre-Flights that have no call night, and in solo rooms (Window Seat solo included, finished with a proof). Skip: none. Its points are Pre-Flight points and stop once Early Bird is decided; presenting at the finale earns the night's 20 in Trip Season.
3. Crown ties: equal **raw points** make a tie (before the older Showcase / earliest-finish order); the Captain confirms, even when tied; the tie stays pending (no timeout) and can't be confirmed after the trip locks; 3+ ties are recorded the same way. Open: Co-Captain, timeout / fallback, 3+ ties.

**How it's built**

- `answer_card` schedule items (per player per day, `variant` = the day so a crew gets different prompts that day); `answer_card_answers` / `answer_card_reactions` have RLS on and no client grants; `post_answer_card`, `answer_board` (empty until you've posted that day), `react_answer`; `settle_answer_cards` runs from the 5-minute crowning job and inside `crown_season` before Early Bird; idempotent through an advisory lock, `settled_at` and the ledger key. 26 starter prompts.
- Finale Quest 1 is a `sealed_quest` with slot `finale`; the crowning night's first 👍 counts it and Quest 2 as two quests. At-home crews get `trip_quest` items; 9 at-home starter quests; `pick_content` prefers Quest 2 content for Quest 2.
- `crown_ties` (members read, nobody writes); `confirm_crown_tie` (Captain, row lock, same winner again is a no-op, a different one refused). The Trip tab's crown cards show a pending tie, the contenders and the Captain's buttons.
- `{culture}` in content now reads as the destination's country, not the stored country code.

## Consequences

- Spec: R-312, R-321, R-344, R-506 (dev-docs/02); Q7, Q32–Q34 (dev-docs/06).
- Migrations `20261212100000` (B1), `20261212110000` (B2), `20261212120000` (B3); `scrub_deleted_account` removes Answer cards; archive guards on the new tables; `36_authorization` lists `answer_board`.
- Tests: `54_flow_addon_phase2.test.sql`, `e2e/answer-card.spec.ts`; tests 22 and 36 adjusted.
- A tie left pending when the trip locks has no crown on the postcard or stamps.
