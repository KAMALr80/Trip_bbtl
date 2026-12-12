// Rooms as configuration (M2-01, dev-docs/03 §5). Rooms change the content and the theme, never the
// flow (R-002): every room runs the same phases and Play engine, and these values are the only
// place their limits live. The server holds the same table in trip_private.room_rules(room) and
// validates every write against it; supabase/tests/fixtures/rooms.json is checked against both.

export const roomIds = [
  "trip",
  "window_seat",
  "explore_culture",
  "show_culture",
  "game_night",
] as const;
export type RoomId = (typeof roomIds)[number];
export const playModes = ["solo", "crew", "offline"] as const;
export type PlayMode = (typeof playModes)[number];

export type RoomConfig = {
  id: RoomId;
  /** Home time only; Takeoff is Home Missions the day before; Trip Season = experience days (R-108, R-110). */
  atHome: boolean;
  /** Which "Who's playing?" answers a new trip in this room can pick (R-003 – R-006; Dec 2026 room
   * table, PDF p.3, Q39). Trips saved earlier in a mode the room no longer offers keep it. */
  modes: PlayMode[];
  /** Players in one crew, Captain included (R-005, R-901). */
  maxCrew: number;
  /** Trip or experience days (R-112). */
  mainDays: { min: number; max: number };
  /** Pre-Flight days before the first day: min–max, or Skip (stored as 0 days) (R-101, R-105;
   * Dec 2026 add-on: 1–7 or Skip). Trips saved earlier with 8–10 days keep them. */
  preFlightDays: { min: number; max: number; skippable: boolean };
  /** Video-call nights during Pre-Flight (R-204). */
  maxCallNights: number;
  /** Pre-Flight days a new call night needs, so the crew can prepare Quest 1 (Dec 2026 add-on). */
  callNightMinPreFlightDays: number;
  takeoff: "airport_missions" | "home_missions" | "none";
  tripSeasonStart: "arrival_button" | "first_experience_day";
  crowningLabel: "Crowning night" | "Finale night" | "Game night";
  /** Photos each player keeps after Baggage Claim (R-606). */
  photosKept: { group: number; solo: number };
  /** Postcard Picks per player (R-354: 5 for a Window Seat crew). */
  postcardPicksPerPlayer: number;
  dailyQuest: boolean;
  journal: boolean;
  /** Explore a Culture: up to two focuses (R-361, R-363). */
  maxFocuses: number;
  /** Content tags this room draws from (R-007). */
  contentTags: ("trip" | "at_home" | "solo")[];
  /** Points, crowns and stamps; off for the one-night Game Night (R-008). */
  pointsEnabled: boolean;
};

const travel = {
  atHome: false,
  maxCrew: 12,
  mainDays: { min: 1, max: 14 },
  preFlightDays: { min: 1, max: 7, skippable: true },
  maxCallNights: 4,
  callNightMinPreFlightDays: 2,
  takeoff: "airport_missions",
  tripSeasonStart: "arrival_button",
  crowningLabel: "Crowning night",
  photosKept: { group: 6, solo: 10 },
  postcardPicksPerPlayer: 2,
  dailyQuest: false,
  journal: false,
  maxFocuses: 0,
  pointsEnabled: true,
} as const satisfies Partial<RoomConfig>;

const atHome = {
  ...travel,
  atHome: true,
  mainDays: { min: 1, max: 7 },
  takeoff: "home_missions",
  tripSeasonStart: "first_experience_day",
  crowningLabel: "Finale night",
} as const satisfies Partial<RoomConfig>;

export const rooms: Record<RoomId, RoomConfig> = {
  trip: {
    ...travel,
    id: "trip",
    // "Crew on the app (up to 12)", no off-app friends.
    modes: ["crew"],
    contentTags: ["trip"],
  },
  window_seat: {
    ...travel,
    id: "window_seat",
    // "Solo or up to 4 total (incl. the creator)", off-app friends allowed: the existing off-app
    // mode, where friends' names stay on the creator's phone (R-006).
    modes: ["solo", "crew", "offline"],
    maxCrew: 4,
    // A Window Seat crew keeps 10 photos on its shared stamp (R-354).
    photosKept: { group: 10, solo: 10 },
    postcardPicksPerPlayer: 5,
    dailyQuest: true,
    journal: true,
    contentTags: ["trip", "solo"],
  },
  explore_culture: {
    ...atHome,
    id: "explore_culture",
    // "Crew on the app", no off-app friends.
    modes: ["crew"],
    maxFocuses: 2,
    contentTags: ["at_home"],
  },
  show_culture: {
    ...atHome,
    id: "show_culture",
    // "Just me, or a crew of the same culture" (the room's culture, picked at setup), no off-app.
    modes: ["solo", "crew"],
    contentTags: ["at_home"],
  },
  game_night: {
    ...atHome,
    id: "game_night",
    modes: ["crew", "offline"],
    mainDays: { min: 1, max: 1 },
    preFlightDays: { min: 0, max: 0, skippable: false },
    maxCallNights: 0,
    callNightMinPreFlightDays: 0,
    takeoff: "none",
    crowningLabel: "Game night",
    photosKept: { group: 0, solo: 0 },
    postcardPicksPerPlayer: 0,
    contentTags: ["at_home", "trip"],
    pointsEnabled: false,
  },
};

export function roomOf(id: string | null | undefined): RoomConfig {
  return rooms[(roomIds as readonly string[]).includes(id ?? "") ? (id as RoomId) : "trip"];
}
