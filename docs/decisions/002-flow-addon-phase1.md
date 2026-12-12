# 002 · Founder Flow Add-on, Phase 1 (Dec 2026)

**Date:** Dec 11, 2026 · **Source:** "TripJunkies Flow Add-on and Content Guide" (Dec 2026) · **Gap analysis:** `qa/FLOW_ADDON_GAP_ANALYSIS.txt` (baseline `ec1b5c2`)

## Context

The founder's December add-on changes the Pre-Flight rhythm and the content each room gets. Phase 1 takes the five items that need no new game design: Pre-Flight length, a daily Learn card, traveler types for Window Seat crews, a theme for the Games on Flight arcade, and room-specific wrap-up questions. Free-text Answer cards, Quest 1 without a call night, Quest 2 for at-home rooms, the rock-paper-scissors crown tie, regular Bingo / Scavenger Hunt and the new AI content engine are Phase 2 and later.

## Decision

1. **Pre-Flight is 1–7 days or Skip** (was 0–10). Skip keeps its stored form (`preflight_skipped`, 0 days); 0 days alone still means no Pre-Flight. A new **call night needs 2+ Pre-Flight days**. One table holds the limits: `rooms.ts` = `trip_private.room_rules` = `fixtures/rooms.json` (`preFlightDays`, new `callNightMinPreFlightDays`).
2. **Legacy trips keep what they saved.** `check_trip_rules` checks the length only on a new trip or when the length or room changes, so trips with 8–10 days take unrelated edits. `set_call_nights` updates the nights it keeps instead of re-adding them, so only new call nights meet the 2-day rule. Shortening Pre-Flight under a call night is refused with a clear message (Captain tools save the nights first, then retry).
3. **Learn card**: a new `trip_schedule` kind `learn_card`, one crew item per Pre-Flight day, dealt a Daily Discovery fact. "Got it" goes through `answer_daily`: **1 point**, provisional (Q30), Pre-Flight season, once per player (primary key + ledger key). The Daily Discovery quiz stays on question days; the fact-only Discovery of the other Pre-Flight days became the Learn card. 16 starter facts were added.
4. **Window Seat crews** may store up to 2 traveler types (optional; solo stays 1–2 required). `pick_content` already prefers them.
5. **Mix It Up theme**: an optional place or culture, trimmed, ≤ 60 characters, checked with `safeContent`, sent to the model as data with the shared `RULES`; the themed output is checked too. Without a theme the request is unchanged.
6. **Wrap-up room questions**: Explore a Culture and Show your culture get their own pools for the two extra questions. Because answers are keyed by question, only trips created from now on use them (`trips.wrapup_by_room`, default true for new rows, false for every existing trip), the same opt-in pattern as `season_rule`.

## Consequences

- Spec: R-008, R-101, R-204, R-311, R-354, R-602, R-603 (dev-docs/02); Q4, Q30, Q31 (dev-docs/06).
- Migrations: `20261211100000` (A1), `20261211110000` (A2), `20261211120000` (A3), `20261211130000` (A5). Tests: `53_flow_addon_phase1.test.sql`, `wizard-model.test.ts`, `arcade-theme.test.ts`.
- Content coverage is still thin: Learn cards draw from 12 travel facts and 6 at-home facts (+ 24 unreviewed culture candidates); a 7-day Pre-Flight plus Trip Season reuses them. Traveler-type tags exist only on 3 journal prompts. The Phase 2 AI content engine is meant to fill both.
- Existing culture trips that haven't reached Baggage Claim keep the general wrap-up questions.
