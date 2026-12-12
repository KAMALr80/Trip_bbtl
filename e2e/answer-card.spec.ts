// Dec 2026 add-on, Phase 2: the Pre-Flight Answer card (post first, then the crew's answers and
// reactions) and a crown tie the Captain settles after live rock-paper-scissors.
import { expect, test, type Route } from "@playwright/test";
import { sampleTrip, signInWithMockBackend } from "./support/mock-backend";

const ME = "00000000-0000-4000-8000-000000000001";
const MATE = "00000000-0000-4000-8000-000000000002";
const day = (offset: number) => new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);
const iso = (hours: number) => new Date(Date.now() + hours * 3600_000).toISOString();
const trip = { ...sampleTrip, start_date: day(5), end_date: day(9), preflight_days: 7 };
const card = {
  id: "00000000-0000-4000-8000-0000000000c1",
  kind: "answer_card",
  slot: day(0),
  user_id: ME,
  day: day(0),
  opens_at: iso(-2),
  closes_at: iso(10),
  ref_id: null,
  variant: null,
  points: 1,
  is_open: true,
  title: "One must-do",
  body: "What's the one thing you refuse to leave Lisbon without doing?",
  insight: null,
  choices: [],
  items: [],
};
const row = (over: object) => ({
  answer_id: "00000000-0000-4000-8000-0000000000d1",
  author_id: ME,
  author_name: "Tester",
  prompt: card.body,
  body: "Sunset at the miradouro",
  posted_at: iso(0),
  hearts: 0,
  laughs: 0,
  my_reaction: null,
  mine: true,
  reactions_open: false,
  ...over,
});

test("an Answer card shows the crew's answers only after I post", async ({ page }) => {
  const calls = await signInWithMockBackend(page, { trip, rpc: { my_schedule: [card] } });
  let posted = false;
  await page.route("**/rest/v1/rpc/post_answer_card", (route: Route) => {
    posted = true;
    calls.push({ fn: "post_answer_card", body: route.request().postDataJSON() as unknown });
    return route.fulfill({ status: 200, contentType: "application/json", body: "1" });
  });
  await page.route("**/rest/v1/rpc/answer_board", (route: Route) =>
    route.fulfill({
      status: 200,
      contentType: "application/json",
      body: JSON.stringify(
        posted
          ? [
              row({}),
              row({
                answer_id: "00000000-0000-4000-8000-0000000000d2",
                author_id: MATE,
                author_name: "Rechard",
                body: "Pastel de nata at sunrise",
                mine: false,
                hearts: 1,
                reactions_open: true,
              }),
            ]
          : [],
      ),
    }),
  );
  await page.goto(`/t/${trip.id}/play`);
  await page
    .getByRole("navigation", { name: "Trip phases" })
    .getByRole("button", { name: /Pre-Flight/ })
    .click();
  const answer = page.getByRole("region", { name: "Answer card · 1 pt" }).first();
  await expect(answer.getByText(card.body)).toBeVisible();
  await expect(answer.getByText("Pastel de nata at sunrise")).toHaveCount(0);
  await answer.getByLabel("Your answer").fill("  Sunset at the miradouro  ");
  await answer.getByRole("button", { name: "Post my answer" }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "post_answer_card")?.body)
    .toEqual({ p_item: card.id, p_body: "Sunset at the miradouro" });
  await expect(answer.getByText("Pastel de nata at sunrise")).toBeVisible();
  await expect(answer.getByText("Rechard")).toBeVisible();
  // My own answer can't take a reaction; a crew mate's can.
  const mine = answer.getByRole("listitem").filter({ hasText: "Sunset at the miradouro" });
  await expect(mine.getByRole("button", { name: /Heart/ })).toBeDisabled();
  const theirs = answer.getByRole("listitem").filter({ hasText: "Pastel de nata" });
  await theirs.getByRole("button", { name: /Laugh/ }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "react_answer")?.body)
    .toEqual({ p_answer: "00000000-0000-4000-8000-0000000000d2", p_emoji: "laugh" });
});

test("a tied crown waits for the Captain to tap the live winner", async ({ page }) => {
  const calls = await signInWithMockBackend(page, {
    trip,
    rpc: {
      trip_standings: [
        { user_id: ME, points: 12, rank: 1, showcase_points: 0, last_earned_at: iso(-3) },
        { user_id: MATE, points: 12, rank: 1, showcase_points: 0, last_earned_at: iso(-2) },
      ],
      trip_roster: [
        {
          user_id: ME,
          role: "captain",
          display_name: "Tester",
          avatar_url: null,
          joined_at: "2026-10-01T00:00:00Z",
        },
        {
          user_id: MATE,
          role: "player",
          display_name: "Rechard",
          avatar_url: null,
          joined_at: "2026-10-02T00:00:00Z",
        },
      ],
      confirm_crown_tie: null,
    },
    tables: {
      crown_ties: [
        {
          trip_id: trip.id,
          season: "preflight",
          contenders: [ME, MATE],
          points: 12,
          created_at: iso(-1),
          winner_id: null,
          decided_by: null,
          decided_at: null,
        },
      ],
      trip_crowns: [],
    },
  });
  await page.goto(`/t/${trip.id}/trip`);
  const tie = page.getByRole("status").filter({ hasText: "It's a tie!" });
  await expect(tie).toBeVisible();
  await expect(tie.getByText(/rock, paper, scissors/)).toBeVisible();
  await tie.getByRole("button", { name: /won$/ }).last().click();
  await page.getByRole("button", { name: "Confirm" }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "confirm_crown_tie")?.body)
    .toMatchObject({ p_trip: trip.id, p_season: "preflight" });
});
