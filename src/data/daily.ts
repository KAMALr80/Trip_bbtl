// The trip schedule as the player sees it (M3-03) and Daily Discovery / Daily Card answers (M3-04).
import { queryOptions, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import type { Database, Tables } from "@/integrations/supabase/types";
import { rpc } from "./rpc";
import { sendOrQueue } from "./offline/outbox";

export type ScheduleItem = Database["public"]["Functions"]["my_schedule"]["Returns"][number];
export type DailyAnswer = Tables<"daily_answers">;

export const scheduleKeys = {
  schedule: (tripId: string) => ["trip", tripId, "schedule"] as const,
  answers: (tripId: string) => ["trip", tripId, "daily-answers"] as const,
  standings: (tripId: string) => ["trip", tripId, "standings"] as const,
};

export const scheduleQuery = (tripId: string) =>
  queryOptions({
    queryKey: scheduleKeys.schedule(tripId),
    queryFn: async () => {
      const { data, error } = await rpc("my_schedule", { p_trip: tripId, p_at: null });
      if (error) throw error;
      return data ?? [];
    },
    staleTime: 60_000,
  });

export const dailyAnswersQuery = (tripId: string) =>
  queryOptions({
    queryKey: scheduleKeys.answers(tripId),
    queryFn: async () => {
      const { data, error } = await supabase
        .from("daily_answers")
        .select("*")
        .eq("trip_id", tripId);
      if (error) throw error;
      return data ?? [];
    },
    staleTime: 60_000,
  });

/** My view of the schedule: the crew's items and mine, with text only once an item has opened. */
export function useMySchedule(tripId: string | null | undefined) {
  return useQuery({ ...scheduleQuery(tripId ?? ""), enabled: !!tripId });
}

export function useDailyAnswers(tripId: string | null | undefined) {
  return useQuery({ ...dailyAnswersQuery(tripId ?? ""), enabled: !!tripId });
}

export type DailyResult = Database["public"]["Functions"]["answer_daily"]["Returns"][number];

/**
 * Answer a Daily Discovery or Daily Card; refreshes my answers and the standings. With no network
 * the answer waits in the outbox (M4-04) and the result is `Queued`.
 */
export function useAnswerDaily(tripId: string, userId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    networkMode: "always",
    mutationFn: ({ item, choice }: { item: string; choice: number | null }) =>
      sendOrQueue<DailyResult | null>(
        userId,
        { kind: "answer_daily", tripId, item, choice },
        null,
        crypto.randomUUID(),
      ),
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: scheduleKeys.answers(tripId) }),
        queryClient.invalidateQueries({ queryKey: scheduleKeys.standings(tripId) }),
      ]),
  });
}

/** Today's open item of a kind (the latest that has opened and not closed), if any. */
export function openItem(items: ScheduleItem[] | undefined, kind: string, now: number) {
  return (items ?? [])
    .filter(
      (i) =>
        i.kind === kind &&
        i.is_open &&
        new Date(i.opens_at).getTime() <= now &&
        (!i.closes_at || new Date(i.closes_at).getTime() > now),
    )
    .at(-1);
}

// ---------------------------------------------------------------- Answer cards (Dec 2026 add-on, B1)
// The server keeps the post-first rule: answer_board is empty until I've posted that day.
export type AnswerRow = Database["public"]["Functions"]["answer_board"]["Returns"][number];

export const answerKeys = {
  board: (tripId: string, day: string) => ["trip", tripId, "answer-board", day] as const,
};

export function useAnswerBoard(tripId: string, day: string | null | undefined) {
  return useQuery({
    queryKey: answerKeys.board(tripId, day ?? ""),
    queryFn: async () => {
      const { data, error } = await rpc("answer_board", { p_trip: tripId, p_day: day! });
      if (error) throw error;
      return data ?? [];
    },
    enabled: !!day,
    staleTime: 15_000,
  });
}

/** Post my answer: the board opens and the standings move. */
export function usePostAnswer(tripId: string, day: string | null | undefined) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({ item, body }: { item: string; body: string }) => {
      const { data, error } = await rpc("post_answer_card", { p_item: item, p_body: body });
      if (error) throw error;
      return data ?? 0;
    },
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: answerKeys.board(tripId, day ?? "") }),
        queryClient.invalidateQueries({ queryKey: scheduleKeys.standings(tripId) }),
      ]),
  });
}

/** Heart or laugh a crew mate's answer; null removes my reaction. */
export function useReactAnswer(tripId: string, day: string | null | undefined) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({ answer, emoji }: { answer: string; emoji: "heart" | "laugh" | null }) => {
      const { error } = await rpc("react_answer", { p_answer: answer, p_emoji: emoji });
      if (error) throw error;
    },
    onSettled: () =>
      queryClient.invalidateQueries({ queryKey: answerKeys.board(tripId, day ?? "") }),
  });
}

// ---------------------------------------------------------------- Window Seat day rating (C2, Dec 2026)
// 1–5 on the main card, my own rows only; no points (decision 004).
export const wsKeys = {
  ratings: (tripId: string) => ["trip", tripId, "ws-ratings"] as const,
};

export function useWsRatings(tripId: string, enabled: boolean) {
  return useQuery({
    queryKey: wsKeys.ratings(tripId),
    queryFn: async () => {
      const { data, error } = await rpc("my_ws_ratings", { p_trip: tripId });
      if (error) throw error;
      return data ?? [];
    },
    enabled,
    staleTime: 60_000,
  });
}

export function useRateWsDay(tripId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({ item, rating }: { item: string; rating: number }) => {
      const { data, error } = await rpc("rate_ws_day", { p_item: item, p_rating: rating });
      if (error) throw error;
      return data;
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: wsKeys.ratings(tripId) }),
  });
}

// ---------------------------------------------------------------- Teach It (C3, Dec 2026)
// Show Your Culture's Learn card: the player writes the fact. Solo stays private; a crew sees each
// other's after posting. Only through teach_it_board / post_teach_it.
export type TeachRow = Database["public"]["Functions"]["teach_it_board"]["Returns"][number];

export const teachKeys = {
  board: (tripId: string, day: string) => ["trip", tripId, "teach-board", day] as const,
};

export function useTeachBoard(tripId: string, day: string | null | undefined) {
  return useQuery({
    queryKey: teachKeys.board(tripId, day ?? ""),
    queryFn: async () => {
      const { data, error } = await rpc("teach_it_board", { p_trip: tripId, p_day: day! });
      if (error) throw error;
      return data ?? [];
    },
    enabled: !!day,
    staleTime: 15_000,
  });
}

/** Post (or edit) my fact; the first post scores the Learn point once. Returns the points this call earned. */
export function usePostTeachIt(tripId: string, day: string | null | undefined) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({ item, body }: { item: string; body: string }) => {
      const { data, error } = await rpc("post_teach_it", { p_item: item, p_body: body });
      if (error) throw error;
      return data ?? 0;
    },
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: teachKeys.board(tripId, day ?? "") }),
        queryClient.invalidateQueries({ queryKey: scheduleKeys.answers(tripId) }),
        queryClient.invalidateQueries({ queryKey: scheduleKeys.standings(tripId) }),
      ]),
  });
}
