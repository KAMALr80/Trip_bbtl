// Window Seat's day (C2, Dec 2026): one main card (photo, note and a 1–5 rating of the day) and two
// quick cards. Quick cards are a tap and earn nothing; the rating earns nothing either and only I
// see it here (the trip guide shows it like a journal entry, names only for players who opted in).
import { Button } from "@/components/ui/button";
import {
  useAnswerDaily,
  useDailyAnswers,
  useRateWsDay,
  useWsRatings,
  type ScheduleItem,
} from "@/data/daily";
import { isQueued, usePendingAction } from "@/data/offline/outbox";
import { useT } from "@/i18n";
import { friendlyError } from "@/lib/friendly-error";
import type { TripWithRole } from "@/lib/trips";

/** The day's 1–5 rating, on the Window Seat main card. */
export function DayRating({
  trip,
  item,
  viewOnly,
}: {
  trip: TripWithRole;
  item: ScheduleItem;
  viewOnly?: boolean | undefined;
}) {
  const t = useT();
  const ratings = useWsRatings(trip.id, true);
  const rate = useRateWsDay(trip.id);
  const saved = ratings.data?.find((r) => r.schedule_id === item.id)?.rating ?? null;
  const shown = rate.isPending ? (rate.variables?.rating ?? saved) : saved;
  return (
    <div className="mt-3">
      <p className="text-sm font-semibold" id={`rate-${item.id}`}>
        {t("windowSeat.rateDay")}
      </p>
      <div className="mt-1 flex gap-1" role="group" aria-labelledby={`rate-${item.id}`}>
        {[1, 2, 3, 4, 5].map((n) => (
          <Button
            key={n}
            type="button"
            size="sm"
            variant={shown !== null && n <= shown ? "playful" : "outline"}
            className="min-h-11 min-w-11"
            aria-pressed={shown === n}
            aria-label={t("windowSeat.stars", { count: n })}
            disabled={viewOnly || rate.isPending}
            onClick={() => rate.mutate({ item: item.id, rating: n })}
          >
            {shown !== null && n <= shown ? "★" : "☆"}
          </Button>
        ))}
      </div>
      <p className="text-xs text-muted-foreground mt-1">
        {saved !== null ? t("windowSeat.rated", { count: saved }) : t("windowSeat.rateHint")}
      </p>
      {rate.error && (
        <p className="text-xs text-destructive mt-1" role="alert">
          {t("quests.error", { reason: friendlyError(rate.error) })}
        </p>
      )}
    </div>
  );
}

/** Today's two quick cards: one tap each, no points. */
export function QuickCards({
  trip,
  userId,
  items,
  viewOnly,
}: {
  trip: TripWithRole;
  userId: string;
  items: ScheduleItem[];
  viewOnly?: boolean | undefined;
}) {
  const t = useT();
  return (
    <section className="grid gap-2" aria-label={t("windowSeat.quickTitle")}>
      {items.map((item, i) => (
        <QuickCard
          key={item.id}
          trip={trip}
          userId={userId}
          item={item}
          n={i + 1}
          of={items.length}
          viewOnly={viewOnly}
        />
      ))}
    </section>
  );
}

function QuickCard({
  trip,
  userId,
  item,
  n,
  of,
  viewOnly,
}: {
  trip: TripWithRole;
  userId: string;
  item: ScheduleItem;
  n: number;
  of: number;
  viewOnly?: boolean | undefined;
}) {
  const t = useT();
  const answers = useDailyAnswers(trip.id);
  const answer = useAnswerDaily(trip.id, userId);
  const pending = usePendingAction(`answer_daily:${item.id}`);
  const done =
    !!answers.data?.some((a) => a.schedule_id === item.id) ||
    (!!answer.data && !isQueued(answer.data));
  const label = t("windowSeat.quick", { n, of });
  return (
    <article className="app-card" aria-label={label}>
      <p className="text-xs font-bold uppercase text-muted-foreground">{label}</p>
      {item.title && <h3 className="font-display font-extrabold mt-1">{item.title}</h3>}
      {item.body && <p className="text-sm mt-1">{item.body}</p>}
      {done ? (
        <p className="text-sm font-bold mt-2" role="status">
          {t("windowSeat.quickDone")}
        </p>
      ) : pending ? (
        <p className="text-sm font-bold mt-2" role="status">
          {t("offline.waiting")}
        </p>
      ) : (
        !viewOnly && (
          <Button
            className="mt-2 w-full min-h-11"
            variant="outline"
            disabled={answer.isPending}
            onClick={() => answer.mutate({ item: item.id, choice: null })}
          >
            {t("daily.done")}
          </Button>
        )
      )}
      {answer.error && (
        <p className="text-xs text-destructive mt-1" role="alert">
          {t("daily.error", { reason: friendlyError(answer.error) })}
        </p>
      )}
    </article>
  );
}
