// Dec 2026 add-on, Phase 3 (decision 004): an at-home solo Surprise Drop (C1), Window Seat's rating
// and quick cards (C2), Show Your Culture's Teach it card (C3) and approving an AI draft (C4).
import { expect, test, type Route } from "@playwright/test";
import { sampleTrip, signInWithMockBackend } from "./support/mock-backend";

const ME = "00000000-0000-4000-8000-000000000001";
const MATE = "00000000-0000-4000-8000-000000000002";
const day = (offset: number) => new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);
const iso = (hours: number) => new Date(Date.now() + hours * 3600_000).toISOString();
const preflight = { start_date: day(5), end_date: day(9), preflight_days: 7 };
const item = (over: object) => ({
  slot: day(0),
  day: day(0),
  ref_id: null,
  insight: null,
  choices: [],
  items: [],
  variant: null,
  points: null,
  is_open: true,
  opens_at: iso(-2),
  closes_at: iso(10),
  title: null,
  body: null,
  user_id: null,
  ...over,
});
const json = (route: Route, body: unknown) =>
  route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });

async function openPreFlight(page: import("@playwright/test").Page, tripId: string) {
  await page.goto(`/t/${tripId}/play`);
  await page
    .getByRole("navigation", { name: "Trip phases" })
    .getByRole("button", { name: /Pre-Flight/ })
    .click();
}

test("C1: an at-home solo Bingo drop is honor system, with no live option", async ({ page }) => {
  const trip = { ...sampleTrip, ...preflight, room: "explore_culture", play_mode: "solo" };
  await signInWithMockBackend(page, {
    trip,
    rpc: {
      my_schedule: [
        item({
          id: "00000000-0000-4000-8000-0000000000e1",
          kind: "surprise_drop",
          variant: "bingo",
          title: "Kitchen bingo",
          body: "Spot these at home or at your local store today.",
          items: ["a", "b", "c", "d", "e", "f", "g", "h", "i"].map((x) => `square ${x}`),
          closes_at: iso(20),
        }),
      ],
    },
  });
  await openPreFlight(page, trip.id);
  const drop = page.getByRole("region", { name: "Surprise Drop · Bingo" });
  await expect(drop.getByRole("listitem")).toHaveCount(9);
  await expect(drop.getByText(/honor system/)).toBeVisible();
  await expect(drop.getByRole("button", { name: /present it live/ })).toHaveCount(0);
});

test("C2: Window Seat rates the day on the main card and taps the quick cards", async ({
  page,
}) => {
  const trip = { ...sampleTrip, ...preflight, room: "window_seat", play_mode: "solo" };
  const main = "00000000-0000-4000-8000-0000000000f1";
  const quick = ["00000000-0000-4000-8000-0000000000f2", "00000000-0000-4000-8000-0000000000f3"];
  let rated: number | null = null;
  const calls = await signInWithMockBackend(page, {
    trip,
    rpc: {
      my_schedule: [
        item({
          id: main,
          kind: "ws_quest",
          user_id: ME,
          points: 5,
          title: "Market morning",
          body: "Find the busiest stall and snap what everyone is buying.",
        }),
        item({
          id: quick[0],
          kind: "ws_quick",
          slot: `${day(0)}#1`,
          user_id: ME,
          body: "Learn one local slang word.",
        }),
        item({
          id: quick[1],
          kind: "ws_quick",
          slot: `${day(0)}#2`,
          user_id: ME,
          body: "Pick the colour you saw most today.",
        }),
      ],
      answer_daily: [{ points: 0, correct: null, answer: null }],
    },
  });
  await page.route("**/rest/v1/rpc/my_ws_ratings", (route) =>
    json(route, rated ? [{ schedule_id: main, day: day(0), rating: rated }] : []),
  );
  await page.route("**/rest/v1/rpc/rate_ws_day", (route) => {
    const body = route.request().postDataJSON() as { p_item: string; p_rating: number };
    calls.push({ fn: "rate_ws_day", body });
    rated = body.p_rating;
    return json(route, body.p_rating);
  });
  await openPreFlight(page, trip.id);
  const card = page.getByRole("article", { name: /Today's quest/ });
  await expect(card.getByText("Rate your day")).toBeVisible();
  await card.getByRole("button", { name: "4 stars" }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "rate_ws_day")?.body)
    .toEqual({ p_item: main, p_rating: 4 });
  await expect(card.getByText(/You rated today 4 stars/)).toBeVisible();
  const quickCards = page.getByRole("region", { name: "Quick cards" });
  await expect(quickCards.getByRole("article")).toHaveCount(2);
  await quickCards
    .getByRole("article", { name: "Quick card 1 of 2" })
    .getByRole("button", { name: "Done it" })
    .click();
  await expect
    .poll(() => calls.find((c) => c.fn === "answer_daily")?.body)
    .toEqual({ p_item: quick[0], p_choice: null });
});

test("C3: Teach it takes my own fact, then shows the crew's", async ({ page }) => {
  const trip = { ...sampleTrip, ...preflight, room: "show_culture", destination: "Mexico" };
  const card = "00000000-0000-4000-8000-0000000000a9";
  let posted = false;
  const calls = await signInWithMockBackend(page, {
    trip,
    rpc: {
      my_schedule: [
        item({
          id: card,
          kind: "learn_card",
          variant: "teach",
          points: 1,
          title: "A word from home",
          body: "Teach the crew a word from Mexico and what it means.",
        }),
      ],
    },
  });
  const row = (over: object) => ({
    entry_id: "00000000-0000-4000-8000-0000000000b9",
    author_id: ME,
    author_name: "Tester",
    prompt: "Teach the crew a word from Mexico and what it means.",
    body: "Sobremesa is the chat that lingers after a meal.",
    posted_at: iso(0),
    edited_at: null,
    mine: true,
    ...over,
  });
  await page.route("**/rest/v1/rpc/teach_it_board", (route) =>
    json(
      route,
      posted
        ? [
            row({}),
            row({
              entry_id: "00000000-0000-4000-8000-0000000000ba",
              author_id: MATE,
              author_name: "Rechard",
              body: "Alebrijes are bright folk-art creatures.",
              mine: false,
            }),
          ]
        : [],
    ),
  );
  await page.route("**/rest/v1/rpc/post_teach_it", (route) => {
    posted = true;
    calls.push({ fn: "post_teach_it", body: route.request().postDataJSON() as unknown });
    return json(route, 1);
  });
  await page.goto("/home");
  const teach = page.getByRole("region", { name: /Teach it/ }).first();
  await expect(
    teach.getByText("Teach the crew a word from Mexico and what it means."),
  ).toBeVisible();
  await expect(teach.getByRole("button", { name: "Got it" })).toHaveCount(0);
  await teach.getByLabel("Your fact").fill("  Sobremesa is the chat that lingers after a meal.  ");
  await teach.getByRole("button", { name: "Post my fact" }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "post_teach_it")?.body)
    .toEqual({ p_item: card, p_body: "Sobremesa is the chat that lingers after a meal." });
  await expect(teach.getByText("Alebrijes are bright folk-art creatures.")).toBeVisible();
  await expect(teach.getByText("Rechard")).toBeVisible();
});

test("C3: the crew's facts show before I post (Q36, audit DEF-07)", async ({ page }) => {
  const trip = { ...sampleTrip, ...preflight, room: "show_culture", destination: "Mexico" };
  await signInWithMockBackend(page, {
    trip,
    rpc: {
      my_schedule: [
        item({
          id: "00000000-0000-4000-8000-0000000000aa",
          kind: "learn_card",
          variant: "teach",
          points: 1,
          title: "A word from home",
          body: "Teach the crew a word from Mexico and what it means.",
        }),
      ],
      teach_it_board: [
        {
          entry_id: "00000000-0000-4000-8000-0000000000bb",
          author_id: MATE,
          author_name: "Rechard",
          prompt: "Teach the crew a word from Mexico and what it means.",
          body: "Alebrijes are bright folk-art creatures.",
          posted_at: iso(0),
          edited_at: null,
          mine: false,
        },
      ],
    },
  });
  await page.goto("/home");
  const teach = page.getByRole("region", { name: /Teach it/ }).first();
  await expect(teach.getByText("Alebrijes are bright folk-art creatures.")).toBeVisible();
  await expect(teach.getByRole("button", { name: "Post my fact" })).toBeVisible();
  await expect(teach.getByText(/You're the first to teach today/)).toHaveCount(0);
});

test("C4: an admin approves an AI draft; the generator form is there", async ({ page }) => {
  const draft = {
    id: "00000000-0000-4000-8000-0000000000c9",
    kind: "answer_card",
    rooms: ["explore_culture"],
    modes: ["at_home"],
    focus: "food",
    culture: "Japan",
    vibe: null,
    difficulty: null,
    min_age: 18,
    alcohol: false,
    title: null,
    body: "Which Japanese breakfast dish would you try first, and why?",
    insight: null,
    choices: [],
    answer: null,
    items: [],
    layer: "food",
    task_type: "share",
    locale: "en",
    source: "ai",
    source_ref: "ai-0001",
    reviewed: false,
    review_note: "AI draft · admin:1",
    active: false,
    created_at: iso(-1),
    updated_at: iso(-1),
  };
  const calls = await signInWithMockBackend(page, {
    trip: sampleTrip,
    rpc: {
      is_app_admin: true,
      admin_content_items: [draft],
      admin_save_content_item: { ...draft, reviewed: true, active: true },
    },
  });
  await page.goto("/me?section=content-admin");
  await expect(page.getByText(draft.body)).toBeVisible();
  await expect(page.getByText(/AI draft/).first()).toBeVisible();
  await page.getByRole("button", { name: "Approve" }).click();
  await expect
    .poll(() => calls.find((c) => c.fn === "admin_save_content_item")?.body)
    .toEqual({ p_id: draft.id, p_patch: { reviewed: true, active: true } });
  await page.getByText("Write drafts with AI").click();
  const form = page.getByRole("form", { name: "Write drafts with AI" });
  await expect(form.getByLabel("Culture (at home)")).toBeVisible();
  await expect(form.getByText(/no drinks/)).toBeVisible();
});
