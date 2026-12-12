// M2-05 / M2-07: the Captain setup wizard against the mocked backend. Checks the screens, the
// automatic trip time zone, what is sent to create_trip_v2, and that off-app names stay on the phone.
import { expect, test, type Page } from "@playwright/test";
import { sampleTrip, signInWithMockBackend, type RpcCall } from "./support/mock-backend";

const iso = (d: Date) => d.toISOString().slice(0, 10);
const inDays = (n: number) => new Date(Date.now() + n * 86_400_000);
const dayLabel = (d: Date) =>
  new RegExp(
    `${d.toLocaleString("en-US", { month: "long", timeZone: "UTC" })} ${d.getUTCDate()}, ${d.getUTCFullYear()}`,
  );
async function pickDay(page: Page, d: Date) {
  const day = page.getByRole("button", { name: dayLabel(d) });
  for (let i = 0; i < 3 && !(await day.isVisible()); i++)
    await page.getByRole("button", { name: /next month/i }).click();
  await day.click();
}
const next = (page: Page) => page.getByRole("button", { name: /^(Next|Create)$/ }).click();

test("a Captain sets up a trip to Bali in five screens", async ({ page }) => {
  const calls: RpcCall[] = await signInWithMockBackend(page, {
    trip: sampleTrip,
    rpc: { create_trip_v2: sampleTrip.id },
  });
  await page.goto("/trips/new?room=trip");
  await expect(page.getByRole("heading", { name: "Who's playing?" })).toBeVisible();
  await page.getByRole("radio", { name: /My crew \(on the app\)/ }).click();
  await next(page);

  await expect(page.getByRole("heading", { name: "Where to?" })).toBeVisible();
  await page.getByRole("combobox").first().fill("Indonesia");
  await page.getByRole("option", { name: "Indonesia" }).click();
  await page.getByRole("combobox").nth(1).fill("Bal");
  await page.getByRole("option", { name: "Bali", exact: true }).click();
  await expect(page.getByText("Culture to explore")).toBeVisible();
  await next(page);

  await expect(page.getByRole("heading", { name: "Trip basics" })).toBeVisible();
  await pickDay(page, inDays(10));
  await pickDay(page, inDays(13));
  await expect(page.getByText("4 days")).toBeVisible();
  await expect(page.getByText(/Trip time: Bali \(UTC\+8\)/)).toBeVisible(); // beta note: not New York
  await expect(page.getByLabel("Trip name")).toHaveValue("Bali Crew");
  await next(page);

  await expect(page.getByRole("heading", { name: "Pre-Flight" })).toBeVisible();
  // 1–7 days or Skip; a call night needs 2+ days (Dec 2026 add-on).
  await expect(page.getByText("1 day", { exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Add a call night" })).toHaveCount(0);
  await page.getByRole("button", { name: "More days" }).click();
  await page.getByRole("button", { name: "Add a call night" }).click();
  await page.getByLabel("Call link (optional)").fill("https://meet.example/bali");
  await next(page);

  await expect(page.getByRole("heading", { name: "Trip Season" })).toBeVisible();
  // The Captain picks the crowning day; nothing is pre-filled (founder review).
  await next(page);
  await expect(page.getByRole("alert")).toHaveText("Pick the day and time.");
  await page.getByRole("combobox", { name: "Day" }).selectOption(iso(inDays(13)));
  await next(page);
  await expect(page.getByRole("alert")).toHaveText("Add where it happens.");
  await page.getByLabel("Where").fill("The villa rooftop");
  await next(page);

  await expect(page.getByRole("heading", { name: "Invite your crew" })).toBeVisible();
  await expect(page.getByLabel(`Join code ${sampleTrip.join_code}`)).toBeVisible();
  const created = calls.find((c) => c.fn === "create_trip_v2")?.body as {
    p_setup: Record<string, unknown>;
  };
  expect(created.p_setup).toMatchObject({
    room: "trip",
    playMode: "crew",
    destination: "Bali, Indonesia",
    tripTz: "Asia/Makassar",
    startDate: iso(inDays(10)),
    endDate: iso(inDays(13)),
    preflightDays: 2,
    crowningPlace: "The villa rooftop",
  });
  expect((created.p_setup["callNights"] as unknown[]).length).toBe(1);
  expect(calls.filter((c) => c.fn === "save_trip_draft").length).toBe(4); // after each screen

  await page.getByRole("button", { name: "Done · open Play" }).click();
  await expect(page).toHaveURL(new RegExp(`/t/${sampleTrip.id}/play$`));
});

test("Home search's country fills the destination once, then leaves the URL", async ({ page }) => {
  await signInWithMockBackend(page);
  await page.goto("/trips/new?room=trip&country=PT");
  await expect(page.getByRole("heading", { name: "Who's playing?" })).toBeVisible();
  await page.getByRole("radio", { name: /My crew \(on the app\)/ }).click();
  await next(page);
  await expect(page.getByRole("heading", { name: "Where to?" })).toBeVisible();
  await expect(page.getByRole("combobox").first()).toHaveValue("Portugal");
  // A refresh from here must reload the saved draft, not start a new one from the country.
  await expect(page).not.toHaveURL(/country=/);
});

test("a refresh keeps the screen, and can't skip ahead", async ({ page }) => {
  await signInWithMockBackend(page);
  await page.goto("/trips/new?room=window_seat&step=3");
  await expect(page.getByRole("heading", { name: "Who's playing?" })).toBeVisible();
  await expect(page).toHaveURL(/step=0/);
});

test("off-app friends' names stay on the phone (R-006)", async ({ page }) => {
  const calls = await signInWithMockBackend(page, {
    trip: sampleTrip,
    rpc: { create_trip_v2: sampleTrip.id },
  });
  await page.goto("/trips/new?room=game_night");
  await page.getByRole("radio", { name: /Friends off the app/ }).click();
  await next(page);
  await expect(page.getByRole("heading", { name: "Who's playing with you?" })).toBeVisible();
  await page.getByLabel("Friend's first name").fill("Ana");
  await page.getByRole("button", { name: "Add" }).click();
  await page.getByLabel("Friend's first name").fill("Bo");
  await page.getByRole("button", { name: "Add" }).click();
  await expect(page.getByRole("listitem")).toHaveCount(2);
  expect(JSON.stringify(calls)).not.toMatch(/"Ana"|"Bo"/);
  const setup = (
    calls.find((c) => c.fn === "create_trip_v2")?.body as { p_setup: Record<string, unknown> }
  ).p_setup;
  expect(setup).toMatchObject({ room: "game_night", playMode: "offline", crowningAt: null });
});

test("a solo player says what kind of traveler they are (R-351, founder review)", async ({
  page,
}) => {
  const calls = await signInWithMockBackend(page, {
    trip: sampleTrip,
    rpc: { create_trip_v2: sampleTrip.id },
  });
  await page.goto("/trips/new?room=window_seat&country=PT");
  await page.getByRole("radio", { name: /Just me/ }).click();
  await next(page);
  await expect(page.getByRole("heading", { name: "Where to?" })).toBeVisible();
  await page.getByRole("combobox").nth(1).fill("Lisb");
  await page.getByRole("option", { name: "Lisboa", exact: true }).click();
  await next(page);

  await expect(page.getByRole("heading", { name: "Trip basics" })).toBeVisible();
  await expect(page.getByText("What kind of traveler are you?")).toBeVisible();
  await pickDay(page, inDays(10));
  await pickDay(page, inDays(13));
  await next(page);
  await expect(page.getByRole("alert")).toHaveText("Pick what kind of traveler you are (1 or 2).");
  await page.getByRole("button", { name: "Foodie" }).click();
  await page.getByRole("button", { name: "Explorer" }).click();
  // Two at most: the rest wait until one is unpicked.
  await expect(page.getByRole("button", { name: "Shopper" })).toBeDisabled();
  await expect(page.getByRole("button", { name: "Foodie" })).toHaveAttribute(
    "aria-pressed",
    "true",
  );
  await next(page);

  await expect(page.getByRole("heading", { name: "Pre-Flight" })).toBeVisible();
  await next(page);
  await expect(page.getByRole("heading", { name: "Trip Season" })).toBeVisible();
  await page.getByRole("combobox", { name: "Day" }).selectOption(iso(inDays(13)));
  await next(page);
  await expect.poll(() => calls.some((c) => c.fn === "create_trip_v2")).toBe(true);
  const setup = (
    calls.find((c) => c.fn === "create_trip_v2")?.body as { p_setup: Record<string, unknown> }
  ).p_setup;
  expect(setup).toMatchObject({ playMode: "solo", travelerTypes: ["foodie", "explorer"] });
});

test("each room offers the ways to play from the Dec 2026 room table (PDF p.3, Q39)", async ({
  page,
}) => {
  await signInWithMockBackend(page);
  const offered: Record<string, string[]> = {};
  for (const room of ["trip", "window_seat", "explore_culture", "show_culture", "game_night"]) {
    await page.goto(`/trips/new?room=${room}`);
    const group = page.getByRole("radiogroup", { name: "Who's playing in this room?" });
    await expect(group).toBeVisible();
    offered[room] = (await group.getByRole("radio").allInnerTexts()).map((s) => s.split("\n")[0]!);
  }
  expect(offered).toEqual({
    trip: ["My crew (on the app)"],
    window_seat: ["Just me", "My crew (on the app)", "Friends off the app"],
    explore_culture: ["My crew (on the app)"],
    show_culture: ["Just me", "My crew (on the app)"],
    game_night: ["My crew (on the app)", "Friends off the app"],
  });
});
