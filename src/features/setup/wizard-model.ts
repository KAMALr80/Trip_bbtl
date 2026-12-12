// Captain setup wizard, the rules without the screens (M2-05, M2-07; R-201 – R-207). Which screens a
// room shows, what each screen needs before Next, and how the answers become create_trip_v2's input.
// The server checks everything again; this keeps the Captain from getting there with a mistake.
import { addDays, phaseBoundaries, zonedInstant } from "@/features/trip/phase";
import { rooms, type PlayMode, type RoomConfig, type RoomId } from "@/features/trip/rooms";

/** 0 Who's playing (asked first, Q2) · 1 Where to? · 2 Basics · 3 Pre-Flight · 4 Trip Season · 5 Invite */
export type Step = 0 | 1 | 2 | 3 | 4 | 5;
export const lastStep: Step = 5;

export type CallNightDraft = { date: string; time: string; callLink: string; secondLink: string };
type DraftFields = {
  room: RoomId;
  playMode: PlayMode;
  country: string | null;
  region: string | null;
  city: string | null;
  lat: number | null;
  lng: number | null;
  cultures: string[];
  focuses: string[];
  name: string;
  startDate: string;
  endDate: string;
  vibe: "family" | "chill" | "party";
  /** Solo and Window Seat crews: "What kind of traveler?" (R-351), up to 2 (asksTravelerType). */
  travelerTypes: TravelerType[];
  hasMinors: boolean;
  tripTz: string | null;
  preflightDays: number;
  preflightSkipped: boolean;
  callNights: CallNightDraft[];
  crowningDate: string;
  crowningTime: string;
  crowningPlace: string;
  crowningCallLink: string;
  /** Furthest screen reached, so a refresh can't skip ahead. */
  reached: Step;
};
/** Every answer is optional until its screen; undefined clears one. */
export type SetupDraft = { [K in keyof DraftFields]?: DraftFields[K] | undefined };

export const focusIds = [
  "food",
  "music",
  "language",
  "fashion",
  "holidays",
  "history",
  "art",
  "games",
  "manners",
  "folklore",
  "film",
] as const;

/** The traveler types a solo player picks from (trip_private.traveler_types, R-351). */
export const travelerTypeIds = [
  "foodie",
  "explorer",
  "culture",
  "chill",
  "photographer",
  "night_owl",
  "shopper",
] as const;
export type TravelerType = (typeof travelerTypeIds)[number];
export const maxTravelerTypes = 2;

/** Who is asked "What kind of traveler?": solo players (1–2, required, R-351) and a Window Seat crew
 * (0–2, optional, Dec 2026 add-on: the Captain picks for the trip). Other crews aren't asked. */
export const asksTravelerType = (d: SetupDraft) =>
  d.playMode === "solo" || (d.room === "window_seat" && d.playMode === "crew");
export const needsTravelerType = (d: SetupDraft) => d.playMode === "solo";

/** First names a Captain can add for friends off the app (R-006: kept on this phone only): the room's
 * crew size less the Captain, 10 at most. Window Seat is "up to 4 total, incl. the creator" (p.5). */
export const offlineFriendLimit = (room: RoomId | null | undefined) =>
  Math.min(10, (room ? rooms[room].maxCrew : 11) - 1);

/** The screens this room and mode go through, in order. */
export function stepsFor(draft: SetupDraft): Step[] {
  if (draft.room === "game_night") return [0, 5]; // instant: just "Who's playing?" (M2-14)
  return [0, 1, 2, 3, 4, 5];
}
export function nextStep(draft: SetupDraft, step: Step): Step {
  const list = stepsFor(draft);
  return list[Math.min(list.indexOf(step) + 1, list.length - 1)] ?? lastStep;
}
export function prevStep(draft: SetupDraft, step: Step): Step {
  const list = stepsFor(draft);
  return list[Math.max(list.indexOf(step) - 1, 0)] ?? 0;
}

/** Call nights are for crews on the app; solo and one-phone rooms don't have them (Q2 default). */
export const hasCallNights = (d: SetupDraft) =>
  d.playMode === "crew" && !!d.room && rooms[d.room].maxCallNights > 0;

/** A new call night can be added: Pre-Flight isn't skipped and has 2+ days (Dec 2026 add-on). */
export const canAddCallNight = (d: SetupDraft) =>
  hasCallNights(d) &&
  !d.preflightSkipped &&
  (d.preflightDays ?? 0) >= rooms[d.room!].callNightMinPreFlightDays;

/** What a live trip has saved, for Captain tools (see SavedPreflight). */
export const savedPreflight = (
  trip: { preflight_days: number; preflight_skipped: boolean },
  nights: { starts_at: string }[],
): SavedPreflight => ({
  preflightDays: trip.preflight_days,
  preflightSkipped: trip.preflight_skipped,
  callNights: nights.map((n) => Date.parse(n.starts_at)),
});

export type Problem =
  | "room"
  | "mode"
  | "destination"
  | "culture"
  | "focuses"
  | "name"
  | "dates"
  | "datesPast"
  | "atHomeTomorrow"
  | "tooLong"
  | "minorsParty"
  | "travelerType"
  | "tripTz"
  | "preflight"
  | "callNightMinDays"
  | "callNightTime"
  | "callNightWindow"
  | "callNightPast"
  | "tooManyCallNights"
  | "crowning"
  | "crowningDay"
  | "crowningPlace"
  | "link";

const isDate = (s: unknown): s is string => typeof s === "string" && /^\d{4}-\d{2}-\d{2}$/.test(s);
const isTime = (s: unknown): s is string => typeof s === "string" && /^\d{2}:\d{2}$/.test(s);
const okLink = (s: string | undefined) => !s?.trim() || /^https:\/\/\S{3,490}$/i.test(s.trim());
const minutes = (t: string) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5));
const daysBetween = (a: string, b: string) =>
  Math.round((Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86_400_000);

/** A trip's length against its room (R-112): setup and Captain Tools share this one rule. */
export function lengthProblem(
  room: Pick<RoomConfig, "mainDays">,
  startDate: string,
  endDate: string,
): "dates" | "tooLong" | null {
  if (!isDate(startDate) || !isDate(endDate) || endDate < startDate) return "dates";
  const days = daysBetween(startDate, endDate) + 1;
  return days > room.mainDays.max || days < room.mainDays.min ? "tooLong" : null;
}

/** What a live trip already has saved, when Captain tools edit it with the wizard's checks. A
 * Pre-Flight length or call night saved under the older rules (8–10 days, a call night on a 1-day
 * Pre-Flight) stays valid until the Captain changes it; the server keeps the same rule. */
export type SavedPreflight = {
  preflightDays: number;
  preflightSkipped: boolean;
  callNights: number[];
};
export type Context = { homeTz: string; now: number; saved?: SavedPreflight | undefined };
export const today = (ctx: Context) =>
  new Intl.DateTimeFormat("en-CA", { timeZone: ctx.homeTz }).format(new Date(ctx.now));

/** What stops this screen's Next button, or null. */
export function problem(draft: SetupDraft, step: Step, ctx: Context): Problem | null {
  const room = draft.room ? rooms[draft.room] : null;
  if (step === 0) {
    if (!room) return "room";
    if (!draft.playMode || !room.modes.includes(draft.playMode)) return "mode";
    return null;
  }
  if (!room) return "room";
  if (step === 1) {
    if (!draft.country) return room.atHome ? "culture" : "destination";
    if ((draft.focuses?.length ?? 0) > room.maxFocuses) return "focuses";
    return null;
  }
  if (step === 2) {
    const name = draft.name?.trim() ?? "";
    if (name.length < 1 || name.length > 100) return "name";
    if (!isDate(draft.startDate) || !isDate(draft.endDate) || draft.endDate < draft.startDate)
      return "dates";
    const now = today(ctx);
    if (draft.endDate < now) return "datesPast";
    if (room.takeoff === "home_missions" && draft.startDate <= now) return "atHomeTomorrow";
    if (lengthProblem(room, draft.startDate, draft.endDate) === "tooLong") return "tooLong";
    if (draft.hasMinors && draft.vibe === "party") return "minorsParty";
    const types = draft.travelerTypes?.length ?? 0;
    if (
      asksTravelerType(draft) &&
      (types > maxTravelerTypes || (needsTravelerType(draft) && types < 1))
    )
      return "travelerType";
    if (!room.atHome && !draft.tripTz) return "tripTz";
    return null;
  }
  if (step === 3) {
    const pre = draft.preflightDays ?? 0;
    const skipped = !!draft.preflightSkipped;
    const saved = ctx.saved;
    const unchanged = !!saved && saved.preflightDays === pre && saved.preflightSkipped === skipped;
    // 1–7 days or Skip (Dec 2026 add-on); a length saved earlier stays until it's changed.
    if (!skipped && !unchanged && (pre < room.preFlightDays.min || pre > room.preFlightDays.max))
      return "preflight";
    const nights = hasCallNights(draft) ? (draft.callNights ?? []) : [];
    if (nights.length > room.maxCallNights) return "tooManyCallNights";
    // A call night needs 2+ Pre-Flight days. One saved earlier stays while the length is unchanged.
    if (nights.length && (skipped ? 0 : pre) < room.callNightMinPreFlightDays) {
      const kept = new Set(saved?.callNights ?? []);
      const isNew = (n: CallNightDraft) =>
        !isDate(n.date) ||
        !isTime(n.time) ||
        !kept.has(zonedInstant(n.date, minutes(n.time), ctx.homeTz));
      if (!unchanged || nights.some(isNew)) return "callNightMinDays";
    }
    const window = preflightWindow(draft, ctx.homeTz);
    for (const n of nights) {
      if (!isDate(n.date) || !isTime(n.time)) return "callNightTime";
      if (!okLink(n.callLink) || !okLink(n.secondLink)) return "link";
      const at = zonedInstant(n.date, minutes(n.time), ctx.homeTz);
      if (at <= ctx.now) return "callNightPast";
      if (!window || at < window[0] || at >= window[1]) return "callNightWindow";
    }
    return null;
  }
  if (step === 4) {
    if (!isDate(draft.crowningDate) || !isTime(draft.crowningTime)) return "crowning";
    if (!isDate(draft.startDate) || !isDate(draft.endDate)) return "dates";
    if (draft.crowningDate < draft.startDate || draft.crowningDate > draft.endDate)
      return "crowningDay";
    if (draft.playMode !== "solo" && !draft.crowningPlace?.trim()) return "crowningPlace";
    if (!okLink(draft.crowningCallLink)) return "link";
    return null;
  }
  return null;
}

/** [start, end) of Pre-Flight as instants, or null when there is none (Skip or 0 days). */
export function preflightWindow(draft: SetupDraft, homeTz: string): [number, number] | null {
  if (!draft.room || !isDate(draft.startDate) || !isDate(draft.endDate)) return null;
  const b = phaseBoundaries({
    room: draft.room,
    startDate: draft.startDate,
    endDate: draft.endDate,
    preflightDays: draft.preflightDays ?? 0,
    preflightSkipped: !!draft.preflightSkipped,
    homeTz,
    tripTz: draft.tripTz ?? null,
    arrivedAt: null,
    setupComplete: true,
  });
  return b.preflight[1] > b.preflight[0] ? [b.preflight[0], b.preflight[1]] : null;
}

/** Days a Pre-Flight call night can be on (local dates in home time). */
export function callNightDates(draft: SetupDraft, homeTz: string): string[] {
  const w = preflightWindow(draft, homeTz);
  if (!w) return [];
  const local = (t: number) =>
    new Intl.DateTimeFormat("en-CA", { timeZone: homeTz }).format(new Date(t));
  const list: string[] = [];
  for (let d = local(w[0]); d < local(w[1]); d = addDays(d, 1)) list.push(d);
  return list;
}

/** A trip name to start from: the city (or region, or country) plus "Crew" / the room. */
export function suggestedName(draft: SetupDraft, placeName: string): string {
  if (!placeName) return "";
  if (draft.room === "explore_culture") return `Exploring ${placeName}`;
  if (draft.room === "show_culture") return `${placeName} Showcase`;
  return draft.playMode === "solo" ? `${placeName} Solo` : `${placeName} Crew`;
}

/** create_trip_v2's input. Local dates and times become instants in the right zone: call nights
 * in home time (they're before the flight), the crowning night in trip time (R-108). */
export function toSetupPayload(draft: SetupDraft, ctx: Context & { destination: string }) {
  const room = rooms[draft.room!];
  const tripTz = room.atHome ? ctx.homeTz : (draft.tripTz ?? ctx.homeTz);
  const gameNight = draft.room === "game_night";
  const start = gameNight ? today(ctx) : draft.startDate!;
  const nights = hasCallNights(draft) ? (draft.callNights ?? []) : [];
  return {
    room: draft.room,
    playMode: draft.playMode,
    name: gameNight ? ctx.destination : draft.name?.trim(),
    destination: ctx.destination,
    country: draft.country ?? null,
    state: draft.region ?? null,
    city: draft.city ?? null,
    lat: draft.lat ?? null,
    lng: draft.lng ?? null,
    cultures: draft.cultures ?? (draft.country ? [draft.country] : []),
    focuses: draft.focuses ?? [],
    startDate: start,
    endDate: gameNight ? start : draft.endDate,
    vibe: draft.vibe ?? "chill",
    travelerTypes: asksTravelerType(draft) ? (draft.travelerTypes ?? []) : [],
    hasMinors: !!draft.hasMinors,
    preflightDays: draft.preflightSkipped ? 0 : (draft.preflightDays ?? 0),
    preflightSkipped: !!draft.preflightSkipped,
    callNights: nights.map((n) => ({
      startsAt: new Date(zonedInstant(n.date, minutes(n.time), ctx.homeTz)).toISOString(),
      callLink: n.callLink.trim() || null,
      secondLink: n.secondLink.trim() || null,
    })),
    crowningAt:
      gameNight || !draft.crowningDate || !draft.crowningTime
        ? null
        : new Date(
            zonedInstant(draft.crowningDate, minutes(draft.crowningTime), tripTz),
          ).toISOString(),
    crowningPlace: draft.crowningPlace?.trim() || null,
    crowningCallLink: draft.crowningCallLink?.trim() || null,
    homeTz: ctx.homeTz,
    tripTz,
  };
}

const localTime = (at: number, tz: string) =>
  new Intl.DateTimeFormat("en-GB", {
    timeZone: tz,
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).format(new Date(at));
const localDay = (at: number, tz: string) =>
  new Intl.DateTimeFormat("en-CA", { timeZone: tz }).format(new Date(at));

/** A live trip as a draft, so Captain tools edit it with the wizard's own screens and checks. */
export function tripToDraft(
  trip: {
    room: string;
    play_mode: string;
    start_date: string;
    end_date: string;
    preflight_days: number;
    preflight_skipped: boolean;
    trip_timezone: string | null;
    home_timezone: string;
    crowning_at: string | null;
    crowning_place: string | null;
    crowning_call_link: string | null;
  },
  nights: { starts_at: string; call_link: string | null; second_link: string | null }[],
): SetupDraft {
  const room = (rooms[trip.room as RoomId] ? trip.room : "trip") as RoomId;
  const crownTz = rooms[room].atHome
    ? trip.home_timezone
    : (trip.trip_timezone ?? trip.home_timezone);
  const crown = trip.crowning_at ? Date.parse(trip.crowning_at) : null;
  return {
    room,
    playMode: trip.play_mode as PlayMode,
    startDate: trip.start_date,
    endDate: trip.end_date,
    preflightDays: trip.preflight_days,
    // 0 days saved without the Skip flag (the older 0–10 rule, or a direct call) is no Pre-Flight on
    // the server (trips_room_rules: "0 days = none / Skip"), so Captain tools show it as Skip.
    preflightSkipped:
      trip.preflight_skipped || (trip.preflight_days === 0 && rooms[room].preFlightDays.skippable),
    tripTz: trip.trip_timezone,
    callNights: nights
      .filter((n) => Date.parse(n.starts_at) > Date.now())
      .map((n) => ({
        date: localDay(Date.parse(n.starts_at), trip.home_timezone),
        time: localTime(Date.parse(n.starts_at), trip.home_timezone),
        callLink: n.call_link ?? "",
        secondLink: n.second_link ?? "",
      })),
    crowningDate: crown === null ? undefined : localDay(crown, crownTz),
    crowningTime: crown === null ? undefined : localTime(crown, crownTz),
    crowningPlace: trip.crowning_place ?? "",
    crowningCallLink: trip.crowning_call_link ?? "",
  };
}
