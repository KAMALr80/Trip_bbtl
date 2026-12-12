// Daily Discovery and the Pre-Flight Learn card on Home, Daily Card on Play (M3-04, R-311 – R-313,
// R-341; Dec 2026 add-on). Each shows today's item from the schedule; a question takes one tap, a
// Learn card is "Got it", anything else is "Done it". The server scores it (1 for answering, +1 if
// right, Q4; a Learn card is 1) and refuses a second answer.
// C3 (Dec 2026): in Show Your Culture (solo and crew) the Learn card is "Teach it": the player writes
// the fact. Solo stays private; a crew sees each other's once they've posted. Never in public guides.
import { Button } from "@/components/ui/button";
import { useState } from "react";
import {
  openItem,
  useAnswerBoard,
  useAnswerDaily,
  useDailyAnswers,
  useMySchedule,
  usePostAnswer,
  usePostTeachIt,
  useReactAnswer,
  useTeachBoard,
  type ScheduleItem,
} from "@/data/daily";
import { isQueued, usePendingAction } from "@/data/offline/outbox";
import { useMinute } from "@/features/play/PhaseNotice";
import { useAuth } from "@/lib/auth-context";
import { useT } from "@/i18n";
import { friendlyError } from "@/lib/friendly-error";
import type { TripWithRole } from "@/lib/trips";

type Props = { trip: TripWithRole; viewOnly?: boolean | undefined };

/** Home's daily slot: the Pre-Flight Learn card (Dec 2026 add-on) and the Daily Discovery quiz
 * (question days) or Trip Season tip. Each shows only on the days it's scheduled. */
export function DailyDiscovery({ trip, viewOnly }: Props) {
  return (
    <>
      <DailyItem trip={trip} viewOnly={viewOnly} kind="learn_card" />
      <AnswerCard trip={trip} viewOnly={viewOnly} />
      <DailyItem trip={trip} viewOnly={viewOnly} kind="daily_discovery" />
    </>
  );
}

export function DailyCard({ trip, viewOnly }: Props) {
  return (
    <>
      <DailyItem trip={trip} viewOnly={viewOnly} kind="daily_card" />
      <AnswerCard trip={trip} viewOnly={viewOnly} />
    </>
  );
}

const ANSWER_MAX = 280;

/** The Pre-Flight Answer card (Dec 2026 add-on, B1): my own prompt and a short answer. Once I've
 * posted, the server opens the day's board: the crew's answers with their prompts, and a heart or a
 * laugh for each (not my own). The most-reacted answer of the day gets +2 when the day closes. */
export function AnswerCard({ trip, viewOnly }: Props) {
  const t = useT();
  const now = useMinute();
  const schedule = useMySchedule(trip.id);
  const item = openItem(schedule.data, "answer_card", now);
  const day = item?.day ?? null;
  const board = useAnswerBoard(trip.id, day);
  const post = usePostAnswer(trip.id, day);
  const react = useReactAnswer(trip.id, day);
  const [text, setText] = useState("");
  if (!item || (!item.title && !item.body)) return null;
  const rows = board.data ?? [];
  const posted = rows.some((r) => r.mine);
  const error = post.error ?? react.error;
  return (
    <section className="app-card mt-3" aria-label={t("answer.label")}>
      <p className="text-xs font-bold uppercase text-muted-foreground">{t("answer.label")}</p>
      {item.title && <h2 className="font-display text-lg font-extrabold mt-1">{item.title}</h2>}
      {item.body && <p className="text-sm mt-1">{item.body}</p>}
      {!posted && !board.isLoading && viewOnly && (
        <p className="text-xs mt-3">{t("daily.viewOnly")}</p>
      )}
      {!posted && !board.isLoading && !viewOnly && (
        <form
          className="mt-3"
          onSubmit={(e) => {
            e.preventDefault();
            if (text.trim()) post.mutate({ item: item.id, body: text.trim() });
          }}
        >
          <label className="block text-sm font-bold" htmlFor={`answer-${item.id}`}>
            {t("answer.yours")}
          </label>
          <textarea
            id={`answer-${item.id}`}
            className="mt-1 w-full min-h-20 rounded-xl border-2 border-border bg-card p-3 text-base"
            maxLength={ANSWER_MAX}
            value={text}
            onChange={(e) => setText(e.target.value)}
          />
          <p className="text-xs text-muted-foreground">
            {t("answer.hint")} · {text.length}/{ANSWER_MAX}
          </p>
          <Button
            type="submit"
            className="mt-2 w-full min-h-11"
            disabled={post.isPending || !text.trim()}
          >
            {post.isPending ? t("answer.posting") : t("answer.post")}
          </Button>
        </form>
      )}
      {posted && (
        <ul className="mt-3 grid gap-3" aria-label={t("answer.board")}>
          {rows.map((r) => (
            <li key={r.answer_id} className="rounded-xl bg-muted p-3">
              <p className="text-xs font-bold">{r.mine ? t("answer.you") : r.author_name}</p>
              <p className="text-xs text-muted-foreground">{r.prompt}</p>
              <p className="text-sm mt-1 break-words">{r.body}</p>
              <div className="mt-2 flex gap-2" role="group" aria-label={t("answer.react")}>
                {(["heart", "laugh"] as const).map((emoji) => {
                  const on = r.my_reaction === emoji;
                  return (
                    <Button
                      key={emoji}
                      type="button"
                      size="sm"
                      variant={on ? "playful" : "outline"}
                      className="min-h-11"
                      aria-pressed={on}
                      aria-label={t(`answer.${emoji}`, {
                        count: emoji === "heart" ? r.hearts : r.laughs,
                      })}
                      disabled={viewOnly || r.mine || !r.reactions_open || react.isPending}
                      onClick={() =>
                        react.mutate({ answer: r.answer_id, emoji: on ? null : emoji })
                      }
                    >
                      {emoji === "heart" ? "❤️" : "😂"} {emoji === "heart" ? r.hearts : r.laughs}
                    </Button>
                  );
                })}
              </div>
            </li>
          ))}
        </ul>
      )}
      {posted && rows.length === 1 && <p className="text-xs mt-2">{t("answer.alone")}</p>}
      {error && (
        <p className="text-xs text-destructive mt-2" role="alert">
          {t("daily.error", { reason: friendlyError(error) })}
        </p>
      )}
    </section>
  );
}

const TEACH_MAX = 280;

/** Show Your Culture's Learn card (C3): my fact, then (in a crew) everyone's who has posted today. */
function TeachIt({ trip, item, viewOnly }: Props & { item: ScheduleItem }) {
  const t = useT();
  const board = useTeachBoard(trip.id, item.day);
  const post = usePostTeachIt(trip.id, item.day);
  const [text, setText] = useState("");
  const [editing, setEditing] = useState(false);
  const rows = board.data ?? [];
  const mine = rows.find((r) => r.mine);
  const others = rows.filter((r) => !r.mine);
  const crew = trip.play_mode === "crew";
  const label = `${t("daily.learn")} · ${t("teach.label")}`;
  const writing = !viewOnly && !board.isLoading && (!mine || editing);
  return (
    <section className="app-card mt-3" aria-label={label}>
      <p className="text-xs font-bold uppercase text-muted-foreground">{label}</p>
      {item.title && <h2 className="font-display text-lg font-extrabold mt-1">{item.title}</h2>}
      {item.body && <p className="text-sm mt-1">{item.body}</p>}
      {item.insight && <p className="text-xs text-muted-foreground mt-1">{item.insight}</p>}
      {!mine && !board.isLoading && viewOnly && (
        <p className="text-xs mt-3">{t("daily.viewOnly")}</p>
      )}
      {writing && (
        <form
          className="mt-3"
          onSubmit={(e) => {
            e.preventDefault();
            const body = text.trim();
            if (body) post.mutate({ item: item.id, body }, { onSuccess: () => setEditing(false) });
          }}
        >
          <label className="block text-sm font-bold" htmlFor={`teach-${item.id}`}>
            {t("teach.yours")}
          </label>
          <textarea
            id={`teach-${item.id}`}
            className="mt-1 w-full min-h-20 rounded-xl border-2 border-border bg-card p-3 text-base"
            maxLength={TEACH_MAX}
            value={text}
            onChange={(e) => setText(e.target.value)}
          />
          <p className="text-xs text-muted-foreground">
            {t(crew ? "teach.hintCrew" : "teach.hintSolo")} · {text.length}/{TEACH_MAX}
          </p>
          <div className="mt-2 flex gap-2">
            <Button
              type="submit"
              className="min-h-11 flex-1"
              disabled={post.isPending || !text.trim()}
            >
              {post.isPending ? t("answer.posting") : mine ? t("teach.save") : t("teach.post")}
            </Button>
            {mine && (
              <Button
                type="button"
                variant="outline"
                className="min-h-11"
                onClick={() => setEditing(false)}
              >
                {t("contentAdmin.cancel")}
              </Button>
            )}
          </div>
        </form>
      )}
      {mine && !editing && (
        <div className="mt-3 rounded-xl bg-muted p-3">
          <p className="text-xs font-bold">{t("answer.you")}</p>
          <p className="text-sm mt-1 break-words">{mine.body}</p>
          {!viewOnly && (
            <Button
              variant="ghost"
              size="sm"
              className="mt-1 min-h-11 -ml-2"
              onClick={() => {
                setText(mine.body);
                setEditing(true);
              }}
            >
              {t("teach.edit")}
            </Button>
          )}
        </div>
      )}
      {post.data !== undefined && post.data > 0 && (
        <p className="text-sm font-bold mt-2" role="status">
          {t("daily.earned", { count: post.data })}
        </p>
      )}
      {/* The crew's facts show whether or not I've posted yet (Q36: not gated on posting first). */}
      {crew && others.length > 0 && (
        <ul className="mt-3 grid gap-3" aria-label={t("teach.board")}>
          {others.map((r) => (
            <li key={r.entry_id} className="rounded-xl bg-muted p-3">
              <p className="text-xs font-bold">{r.author_name}</p>
              <p className="text-xs text-muted-foreground">{r.prompt}</p>
              <p className="text-sm mt-1 break-words">{r.body}</p>
            </li>
          ))}
        </ul>
      )}
      {mine && crew && others.length === 0 && <p className="text-xs mt-2">{t("teach.alone")}</p>}
      {mine && !crew && <p className="text-xs text-muted-foreground mt-2">{t("teach.private")}</p>}
      {post.error && (
        <p className="text-xs text-destructive mt-2" role="alert">
          {t("daily.error", { reason: friendlyError(post.error) })}
        </p>
      )}
    </section>
  );
}

type DailyKind = "daily_discovery" | "daily_card" | "learn_card";

function DailyItem({ trip, viewOnly, kind }: Props & { kind: DailyKind }) {
  const t = useT();
  const now = useMinute();
  const schedule = useMySchedule(trip.id);
  const answers = useDailyAnswers(trip.id);
  const { user } = useAuth();
  const answer = useAnswerDaily(trip.id, user?.id ?? "");
  const item = openItem(schedule.data, kind, now);
  // An answer given offline, waiting in the outbox (M4-04).
  const pending = usePendingAction(`answer_daily:${item?.id ?? ""}`);
  // A Learn card with no fact dealt yet (empty library) has nothing to show.
  if (!item || (kind === "learn_card" && !item.title && !item.body)) return null;
  if (kind === "learn_card" && item.variant === "teach")
    return <TeachIt trip={trip} item={item} viewOnly={viewOnly} />;
  const mine = answers.data?.find((a) => a.schedule_id === item.id);
  const label =
    kind === "learn_card"
      ? t("daily.learn")
      : kind === "daily_card"
        ? t("daily.card")
        : item.variant === "question"
          ? `${t("daily.discovery")} · ${t("daily.questionDay")}`
          : `${t("daily.discovery")} · ${t("daily.tip")}`;
  const result = isQueued(answer.data) ? null : answer.data;
  const waiting = !mine && !result && !!pending;
  const played = !!mine || !!result || waiting;
  const points = result?.points ?? mine?.points ?? 0;
  const rightAnswer = result?.answer ?? null;

  return (
    <section className="app-card mt-3" aria-label={label}>
      <p className="text-xs font-bold uppercase text-muted-foreground">{label}</p>
      {item.title && <h2 className="font-display text-lg font-extrabold mt-1">{item.title}</h2>}
      {item.body && <p className="text-sm mt-1">{item.body}</p>}
      {item.insight && <p className="text-xs text-muted-foreground mt-1">{item.insight}</p>}
      {!played && !viewOnly && <Choices item={item} busy={answer.isPending} onPick={pick} />}
      {!played && viewOnly && <p className="text-xs mt-3">{t("daily.viewOnly")}</p>}
      {waiting && (
        <p className="text-sm font-bold mt-3" role="status">
          {t("offline.waiting")}
        </p>
      )}
      {played && !waiting && (
        <p className="text-sm font-bold mt-3" role="status">
          {(result?.correct ?? mine?.correct) && `${t("daily.right")} `}
          {points > 0 ? t("daily.earned", { count: points }) : t("daily.noPoints")}
          {rightAnswer !== null && result?.correct === false && item.choices?.[rightAnswer] && (
            <span className="block font-normal">
              {t("daily.answerWas", { answer: item.choices[rightAnswer] })}
            </span>
          )}
          <span className="block text-xs font-normal text-muted-foreground">
            {t("daily.played")}
          </span>
        </p>
      )}
      {answer.error && (
        <p className="text-xs text-destructive mt-2" role="alert">
          {t("daily.error", { reason: friendlyError(answer.error) })}
        </p>
      )}
    </section>
  );

  function pick(choice: number | null) {
    answer.mutate({ item: item!.id, choice });
  }
}

function Choices({
  item,
  busy,
  onPick,
}: {
  item: ScheduleItem;
  busy: boolean;
  onPick: (choice: number | null) => void;
}) {
  const t = useT();
  // Fact days have nothing to answer; their tip is just read.
  if (item.kind === "daily_discovery" && item.variant !== "question") return null;
  const choices = item.kind === "learn_card" ? [] : (item.choices ?? []);
  if (!choices.length)
    return (
      <Button className="mt-3 w-full min-h-11" disabled={busy} onClick={() => onPick(null)}>
        {item.kind === "learn_card" ? t("daily.gotIt") : t("daily.done")}
      </Button>
    );
  return (
    <div className="grid gap-2 mt-3" role="group" aria-label={t("daily.answers")}>
      {choices.map((c, i) => (
        <Button
          key={c}
          variant="outline"
          className="min-h-11 justify-start"
          disabled={busy}
          onClick={() => onPick(i)}
        >
          {c}
        </Button>
      ))}
    </div>
  );
}
