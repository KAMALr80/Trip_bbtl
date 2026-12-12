import { describe, expect, it } from "vitest";
import { rooms } from "@/features/trip/rooms";
import {
  asksTravelerType,
  callNightDates,
  lengthProblem,
  nextStep,
  offlineFriendLimit,
  problem,
  stepsFor,
  suggestedName,
  toSetupPayload,
  type SetupDraft,
} from "./wizard-model";

const ctx = { homeTz: "America/New_York", now: Date.parse("2026-06-01T16:00:00Z") };
const trip: SetupDraft = {
  room: "trip",
  playMode: "crew",
  country: "ID",
  region: "Bali",
  city: "Ubud",
  name: "Bali Crew",
  startDate: "2026-06-10",
  endDate: "2026-06-14",
  vibe: "chill",
  tripTz: "Asia/Makassar",
  preflightDays: 5,
  callNights: [
    { date: "2026-06-07", time: "19:00", callLink: "https://meet.example/x", secondLink: "" },
  ],
  crowningDate: "2026-06-13",
  crowningTime: "20:00",
  crowningPlace: "The villa",
};

describe("setup wizard model (M2-05, M2-07)", () => {
  it("asks Who's playing first, then the five screens (Q2 default)", () => {
    expect(stepsFor(trip)).toEqual([0, 1, 2, 3, 4, 5]);
    expect(stepsFor({ room: "game_night" })).toEqual([0, 5]);
    expect(nextStep({ room: "game_night" }, 0)).toBe(5);
  });
  it("a complete trip passes every screen", () => {
    for (const step of [0, 1, 2, 3, 4] as const)
      expect(problem(trip, step, ctx), `step ${step}`).toBeNull();
  });
  it("offers each room's modes from the Dec 2026 room table (PDF p.3, Q39)", () => {
    const offered = (room: SetupDraft["room"]) =>
      (["solo", "crew", "offline"] as const).filter(
        (m) => problem({ room, playMode: m }, 0, ctx) === null,
      );
    expect(offered("trip")).toEqual(["crew"]);
    expect(offered("window_seat")).toEqual(["solo", "crew", "offline"]);
    expect(offered("explore_culture")).toEqual(["crew"]);
    expect(offered("show_culture")).toEqual(["solo", "crew"]);
    expect(offered("game_night")).toEqual(["crew", "offline"]);
  });
  it("lets off-app friends fill the room with the Captain (Window Seat: 4 in all)", () => {
    expect(offlineFriendLimit("window_seat")).toBe(3);
    expect(offlineFriendLimit("game_night")).toBe(10);
    expect(offlineFriendLimit(undefined)).toBe(10);
  });
  it("checks dates and lengths (R-110, R-112)", () => {
    expect(problem({ ...trip, endDate: "2026-06-24" }, 2, ctx)).toBe("tooLong");
    expect(
      problem(
        { ...trip, room: "explore_culture", startDate: "2026-06-01", endDate: "2026-06-03" },
        2,
        ctx,
      ),
    ).toBe("atHomeTomorrow");
    expect(problem({ ...trip, startDate: "2026-05-20", endDate: "2026-05-25" }, 2, ctx)).toBe(
      "datesPast",
    );
    expect(problem({ ...trip, hasMinors: true, vibe: "party" }, 2, ctx)).toBe("minorsParty");
    expect(problem({ ...trip, tripTz: null }, 2, ctx)).toBe("tripTz");
  });
  it("call nights sit inside Pre-Flight, up to 4 (R-204)", () => {
    expect(callNightDates(trip, ctx.homeTz)).toEqual([
      "2026-06-05",
      "2026-06-06",
      "2026-06-07",
      "2026-06-08",
      "2026-06-09",
    ]);
    expect(
      problem({ ...trip, callNights: [{ ...trip.callNights![0]!, date: "2026-06-10" }] }, 3, ctx),
    ).toBe("callNightWindow");
    expect(problem({ ...trip, preflightSkipped: true }, 3, ctx)).toBe("callNightMinDays");
    expect(problem({ ...trip, callNights: Array(5).fill(trip.callNights![0]) }, 3, ctx)).toBe(
      "tooManyCallNights",
    );
    expect(
      problem(
        { ...trip, callNights: [{ ...trip.callNights![0]!, callLink: "meet.example" }] },
        3,
        ctx,
      ),
    ).toBe("link");
    expect(
      problem(
        { ...trip, playMode: "solo", callNights: Array(5).fill(trip.callNights![0]) },
        3,
        ctx,
      ),
    ).toBeNull();
  });
  it("Pre-Flight is 1 to 7 days or Skip (Dec 2026 add-on)", () => {
    const noNights = { ...trip, callNights: [] };
    expect(problem({ ...noNights, preflightSkipped: true, preflightDays: 0 }, 3, ctx)).toBeNull();
    for (const days of [1, 2, 7])
      expect(problem({ ...noNights, preflightDays: days }, 3, ctx), `${days} days`).toBeNull();
    for (const days of [0, 8, 10])
      expect(problem({ ...noNights, preflightDays: days }, 3, ctx), `${days} days`).toBe(
        "preflight",
      );
    expect(rooms.trip.preFlightDays).toEqual({ min: 1, max: 7, skippable: true });
  });
  it("a trip saved with 8–10 days keeps them until the Captain changes it", () => {
    const legacy = { ...trip, callNights: [], preflightDays: 9 };
    const saved = { preflightDays: 9, preflightSkipped: false, callNights: [] };
    expect(problem(legacy, 3, { ...ctx, saved })).toBeNull();
    expect(problem({ ...legacy, preflightDays: 10 }, 3, { ...ctx, saved })).toBe("preflight");
    expect(problem({ ...legacy, preflightDays: 6 }, 3, { ...ctx, saved })).toBeNull();
  });
  it("a new call night needs 2+ Pre-Flight days; one saved earlier stays", () => {
    const night = (date: string) => ({ date, time: "19:00", callLink: "", secondLink: "" });
    const one = { ...trip, preflightDays: 1, callNights: [night("2026-06-09")] };
    expect(problem(one, 3, ctx)).toBe("callNightMinDays");
    expect(problem({ ...trip, preflightDays: 2, callNights: [night("2026-06-08")] }, 3, ctx)).toBe(
      null,
    );
    // Legacy: a 1-day Pre-Flight with its call night already saved can be re-saved as it is…
    const at = Date.parse("2026-06-09T23:00:00Z"); // 19:00 New York
    const saved = { preflightDays: 1, preflightSkipped: false, callNights: [at] };
    expect(problem(one, 3, { ...ctx, saved })).toBeNull();
    // …but not given a new night, and not shortened to Skip while the night is there.
    expect(
      problem({ ...one, callNights: [{ ...night("2026-06-09"), time: "20:00" }] }, 3, {
        ...ctx,
        saved,
      }),
    ).toBe("callNightMinDays");
    expect(problem({ ...one, preflightSkipped: true }, 3, { ...ctx, saved })).toBe(
      "callNightMinDays",
    );
  });
  it("the crowning night is on a trip day, with a place for groups (R-205)", () => {
    expect(problem({ ...trip, crowningDate: "2026-06-15" }, 4, ctx)).toBe("crowningDay");
    expect(problem({ ...trip, crowningPlace: "" }, 4, ctx)).toBe("crowningPlace");
    expect(problem({ ...trip, crowningPlace: "", playMode: "solo" }, 4, ctx)).toBeNull();
  });
  it("turns local times into instants in the right zone (R-108)", () => {
    const p = toSetupPayload(trip, { ...ctx, destination: "Ubud, Bali, Indonesia" });
    expect(p.callNights[0]!.startsAt).toBe("2026-06-07T23:00:00.000Z"); // 19:00 New York
    expect(p.crowningAt).toBe("2026-06-13T12:00:00.000Z"); // 20:00 Bali
    expect(p.tripTz).toBe("Asia/Makassar");
    expect(p.cultures).toEqual(["ID"]);
  });
  it("at-home rooms use home time; solo has no call nights", () => {
    const p = toSetupPayload(
      { ...trip, room: "show_culture", playMode: "solo", tripTz: "Asia/Tokyo" },
      { ...ctx, destination: "Japan" },
    );
    expect(p.tripTz).toBe("America/New_York");
    expect(p.callNights).toEqual([]);
    expect(p.crowningAt).toBe("2026-06-14T00:00:00.000Z"); // 20:00 New York
  });
  it("a solo player says what kind of traveler they are, 1 or 2 (R-351)", () => {
    const solo: SetupDraft = { ...trip, playMode: "solo" };
    expect(problem(solo, 2, ctx)).toBe("travelerType");
    expect(problem({ ...solo, travelerTypes: ["foodie"] }, 2, ctx)).toBeNull();
    expect(problem({ ...solo, travelerTypes: ["foodie", "explorer"] }, 2, ctx)).toBeNull();
    expect(problem({ ...solo, travelerTypes: ["foodie", "explorer", "chill"] }, 2, ctx)).toBe(
      "travelerType",
    );
    // A crew isn't asked, and nothing is sent for it.
    expect(problem(trip, 2, ctx)).toBeNull();
    const dest = { ...ctx, destination: "Ubud, Bali, Indonesia" };
    expect(toSetupPayload({ ...trip, travelerTypes: ["foodie"] }, dest).travelerTypes).toEqual([]);
    expect(toSetupPayload({ ...solo, travelerTypes: ["foodie"] }, dest).travelerTypes).toEqual([
      "foodie",
    ]);
  });
  it("a Window Seat crew may pick 0 to 2 traveler types for the trip (Dec 2026 add-on)", () => {
    const ws: SetupDraft = { ...trip, room: "window_seat", playMode: "crew" };
    expect(asksTravelerType(ws)).toBe(true);
    expect(problem(ws, 2, ctx)).toBeNull(); // optional for a crew
    expect(problem({ ...ws, travelerTypes: ["foodie"] }, 2, ctx)).toBeNull();
    expect(problem({ ...ws, travelerTypes: ["foodie", "explorer"] }, 2, ctx)).toBeNull();
    expect(problem({ ...ws, travelerTypes: ["foodie", "explorer", "chill"] }, 2, ctx)).toBe(
      "travelerType",
    );
    const dest = { ...ctx, destination: "Lisbon, Portugal" };
    expect(toSetupPayload({ ...ws, travelerTypes: ["foodie"] }, dest).travelerTypes).toEqual([
      "foodie",
    ]);
    // Other crews still aren't asked.
    expect(asksTravelerType({ ...trip, room: "explore_culture" })).toBe(false);
  });
  it("Game Night is tonight, without a crowning night", () => {
    const p = toSetupPayload(
      { room: "game_night", playMode: "offline" },
      { ...ctx, destination: "Game Night" },
    );
    expect([p.startDate, p.endDate, p.crowningAt]).toEqual(["2026-06-01", "2026-06-01", null]);
  });
  it("suggests a name from the place", () => {
    expect(suggestedName(trip, "Ubud")).toBe("Ubud Crew");
    expect(suggestedName({ room: "explore_culture" }, "Japan")).toBe("Exploring Japan");
  });
});

describe("tripToDraft (Captain tools reuse the wizard screens)", () => {
  it("round-trips the zones", async () => {
    const { tripToDraft } = await import("./wizard-model");
    const d = tripToDraft(
      {
        room: "trip",
        play_mode: "crew",
        start_date: "2026-06-10",
        end_date: "2026-06-14",
        preflight_days: 5,
        preflight_skipped: false,
        trip_timezone: "Asia/Makassar",
        home_timezone: "America/New_York",
        crowning_at: "2026-06-13T12:00:00.000Z",
        crowning_place: "The villa",
        crowning_call_link: null,
      },
      [
        {
          starts_at: "2099-06-07T23:00:00.000Z",
          call_link: "https://meet.example/x",
          second_link: null,
        },
      ],
    );
    expect([d.crowningDate, d.crowningTime]).toEqual(["2026-06-13", "20:00"]);
    expect(d.callNights?.[0]).toMatchObject({ date: "2099-06-07", time: "19:00" });
  });

  it("shows a 0-day Pre-Flight saved without Skip as Skip, like the server (page-wise PW-P1-03)", async () => {
    const { tripToDraft } = await import("./wizard-model");
    const trip = {
      room: "trip",
      play_mode: "crew",
      start_date: "2026-06-10",
      end_date: "2026-06-14",
      preflight_days: 0,
      preflight_skipped: false,
      trip_timezone: null,
      home_timezone: "UTC",
      crowning_at: null,
      crowning_place: null,
      crowning_call_link: null,
    };
    expect(tripToDraft(trip, []).preflightSkipped).toBe(true);
    expect(tripToDraft({ ...trip, preflight_days: 3 }, []).preflightSkipped).toBe(false);
    // Game Night has no Pre-Flight to skip.
    expect(tripToDraft({ ...trip, room: "game_night" }, []).preflightSkipped).toBe(false);
  });
});

describe("lengthProblem (QA-B01: Captain Tools and setup share the room's length)", () => {
  it("lets a 1-day trip through, which the old 2–30 day check refused", () => {
    expect(lengthProblem(rooms.trip, "2027-01-10", "2027-01-10")).toBeNull();
    expect(lengthProblem(rooms.game_night, "2027-01-10", "2027-01-10")).toBeNull();
  });
  it("uses the room's maximum: 14 days for a trip, 7 at home", () => {
    expect(lengthProblem(rooms.trip, "2027-01-01", "2027-01-14")).toBeNull();
    expect(lengthProblem(rooms.trip, "2027-01-01", "2027-01-15")).toBe("tooLong");
    expect(lengthProblem(rooms.explore_culture, "2027-01-01", "2027-01-07")).toBeNull();
    expect(lengthProblem(rooms.explore_culture, "2027-01-01", "2027-01-08")).toBe("tooLong");
  });
  it("flags dates that are missing or out of order", () => {
    expect(lengthProblem(rooms.trip, "2027-01-10", "2027-01-09")).toBe("dates");
    expect(lengthProblem(rooms.trip, "", "2027-01-09")).toBe("dates");
  });
});
