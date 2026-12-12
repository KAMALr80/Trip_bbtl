// C4 (Dec 2026): "Write drafts with AI" in the Content admin. The form holds the founder's p.8 inputs
// (room, destination or culture, phase and day, focuses or traveler type, vibe, under-18s, group
// size); the server adds what the library already has so nothing repeats. Drafts are saved pending
// and listed below for review. One request id per attempt: retrying a failed request reuses it, so the
// server replays the stored result instead of paying for (or saving) a second run.
import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { Button } from "@/components/ui/button";
import { useT } from "@/i18n";
import { friendlyError } from "@/lib/friendly-error";
import {
  GEN_FOCUSES,
  GEN_KINDS,
  GEN_PHASES,
  GEN_ROOMS,
  GEN_TRAVELER_TYPES,
  GEN_VIBES,
  KIND_INFO,
  isAtHomeRoom,
  type GenFocus,
  type GenKind,
  type GenPhase,
  type GenRoom,
  type GenTravelerType,
  type GenVibe,
} from "@/lib/content-gen";
import { generateContent } from "@/lib/content-gen.functions";

const field = "mt-1 block min-h-11 w-full rounded-md border bg-background px-2";
const newId = () => crypto.randomUUID();

type Outcome = Awaited<ReturnType<typeof generateContent>>;

export function ContentGenerator({ onDrafts }: { onDrafts: (kind: GenKind) => void }) {
  const t = useT();
  const queryClient = useQueryClient();
  const run = useServerFn(generateContent);
  const [requestId, setRequestId] = useState(newId);
  const [kind, setKind] = useState<GenKind>("answer_card");
  const [room, setRoom] = useState<GenRoom>("explore_culture");
  const [place, setPlace] = useState("");
  const [phase, setPhase] = useState<GenPhase | "">("preflight");
  const [day, setDay] = useState("");
  const [focuses, setFocuses] = useState<GenFocus[]>([]);
  const [travelerType, setTravelerType] = useState<GenTravelerType | "">("");
  const [vibe, setVibe] = useState<GenVibe | "">("");
  const [under18, setUnder18] = useState(false);
  const [all21, setAll21] = useState(false);
  const [groupSize, setGroupSize] = useState("");
  const [count, setCount] = useState(6);
  const [result, setResult] = useState<Outcome | null>(null);

  const rooms = KIND_INFO[kind].rooms;
  const atHome = isAtHomeRoom(room);
  // Any change to the request is a new request (a new id); a retry of the same one keeps it.
  const edit =
    <T,>(set: (v: T) => void) =>
    (v: T) => {
      set(v);
      setRequestId(newId());
      setResult(null);
    };

  const generate = useMutation({
    mutationFn: () =>
      run({
        data: {
          requestId,
          kind,
          room,
          count,
          phase: phase || null,
          day: day ? Number(day) : null,
          destination: atHome ? null : place.trim() || null,
          culture: atHome ? place.trim() || null : null,
          focuses,
          travelerTypes: room === "window_seat" && travelerType ? [travelerType] : [],
          vibe: vibe || null,
          anyoneUnder18: under18,
          all21: !under18 && all21,
          groupSize: groupSize ? Number(groupSize) : null,
          playMode: null,
        },
      }),
    onSuccess: async (out) => {
      setResult(out);
      setRequestId(newId());
      if (out.status === "done") {
        await queryClient.invalidateQueries({ queryKey: ["admin", "content"] });
        onDrafts(kind);
      }
    },
  });

  const message = (out: Outcome) => {
    if (out.status === "done")
      return t("contentAdmin.gen.done", {
        added: out.added,
        rejected: out.rejected,
        duplicates: out.duplicates,
      });
    if (out.status === "running") return t("contentAdmin.gen.running");
    return t(`contentAdmin.gen.fallback.${out.reason}`);
  };

  return (
    <details className="mt-3 rounded-md border p-3">
      <summary className="min-h-11 cursor-pointer py-2 text-sm font-semibold">
        {t("contentAdmin.gen.title")}
      </summary>
      <p className="text-xs text-muted-foreground">{t("contentAdmin.gen.intro")}</p>
      <form
        className="mt-2 space-y-2"
        aria-label={t("contentAdmin.gen.title")}
        onSubmit={(e) => {
          e.preventDefault();
          generate.mutate();
        }}
      >
        <div className="grid grid-cols-2 gap-2">
          <label className="text-sm font-semibold">
            {t("contentAdmin.kind")}
            <select
              className={field}
              value={kind}
              onChange={(e) => {
                const next = e.target.value as GenKind;
                edit(setKind)(next);
                if (!KIND_INFO[next].rooms.includes(room)) setRoom(KIND_INFO[next].rooms[0]!);
              }}
            >
              {GEN_KINDS.map((k) => (
                <option key={k} value={k}>
                  {KIND_INFO[k].one}
                </option>
              ))}
            </select>
          </label>
          <label className="text-sm font-semibold">
            {t("contentAdmin.gen.room")}
            <select
              className={field}
              value={room}
              onChange={(e) => edit(setRoom)(e.target.value as GenRoom)}
            >
              {GEN_ROOMS.filter((r) => rooms.includes(r)).map((r) => (
                <option key={r} value={r}>
                  {t(`contentAdmin.gen.rooms.${r}`)}
                </option>
              ))}
            </select>
          </label>
          <label className="col-span-2 text-sm font-semibold">
            {atHome ? t("contentAdmin.gen.culture") : t("contentAdmin.gen.destination")}
            <input
              className={field}
              required
              maxLength={atHome ? 60 : 80}
              value={place}
              onChange={(e) => edit(setPlace)(e.target.value)}
            />
          </label>
          <label className="text-sm font-semibold">
            {t("contentAdmin.gen.phase")}
            <select
              className={field}
              value={phase}
              onChange={(e) => edit(setPhase)(e.target.value as GenPhase | "")}
            >
              <option value="">—</option>
              {GEN_PHASES.map((p) => (
                <option key={p} value={p}>
                  {t(`contentAdmin.gen.phases.${p}`)}
                </option>
              ))}
            </select>
          </label>
          <label className="text-sm font-semibold">
            {t("contentAdmin.gen.day")}
            <input
              type="number"
              min={1}
              max={60}
              className={field}
              value={day}
              onChange={(e) => edit(setDay)(e.target.value)}
            />
          </label>
          <label className="text-sm font-semibold">
            {t("contentAdmin.fields.vibe")}
            <select
              className={field}
              value={vibe}
              onChange={(e) => edit(setVibe)(e.target.value as GenVibe | "")}
            >
              <option value="">—</option>
              {GEN_VIBES.map((v) => (
                <option key={v} value={v}>
                  {t(`contentAdmin.gen.vibes.${v}`)}
                </option>
              ))}
            </select>
          </label>
          <label className="text-sm font-semibold">
            {t("contentAdmin.gen.groupSize")}
            <input
              type="number"
              min={1}
              max={50}
              className={field}
              value={groupSize}
              onChange={(e) => edit(setGroupSize)(e.target.value)}
            />
          </label>
          {room === "window_seat" && (
            <label className="text-sm font-semibold">
              {t("contentAdmin.gen.travelerType")}
              <select
                className={field}
                value={travelerType}
                onChange={(e) => edit(setTravelerType)(e.target.value as GenTravelerType | "")}
              >
                <option value="">—</option>
                {GEN_TRAVELER_TYPES.map((x) => (
                  <option key={x} value={x}>
                    {x}
                  </option>
                ))}
              </select>
            </label>
          )}
          <label className="text-sm font-semibold">
            {t("contentAdmin.gen.count")}
            <input
              type="number"
              min={1}
              max={10}
              className={field}
              value={count}
              onChange={(e) =>
                edit(setCount)(Math.min(10, Math.max(1, Number(e.target.value) || 1)))
              }
            />
          </label>
        </div>
        <fieldset className="text-sm">
          <legend className="font-semibold">{t("contentAdmin.gen.focuses")}</legend>
          <div className="mt-1 flex flex-wrap gap-3">
            {GEN_FOCUSES.map((f) => (
              <label key={f} className="flex min-h-11 items-center gap-2">
                <input
                  type="checkbox"
                  className="size-5"
                  checked={focuses.includes(f)}
                  disabled={!focuses.includes(f) && focuses.length >= 4}
                  onChange={(e) =>
                    edit(setFocuses)(
                      e.target.checked ? [...focuses, f] : focuses.filter((x) => x !== f),
                    )
                  }
                />
                {f}
              </label>
            ))}
          </div>
        </fieldset>
        <div className="flex flex-wrap gap-4 text-sm font-semibold">
          <label className="flex min-h-11 items-center gap-2">
            <input
              type="checkbox"
              className="size-5"
              checked={under18}
              onChange={(e) => edit(setUnder18)(e.target.checked)}
            />
            {t("contentAdmin.gen.under18")}
          </label>
          <label className="flex min-h-11 items-center gap-2">
            <input
              type="checkbox"
              className="size-5"
              checked={all21 && !under18}
              disabled={under18}
              onChange={(e) => edit(setAll21)(e.target.checked)}
            />
            {t("contentAdmin.gen.all21")}
          </label>
        </div>
        <p className="text-xs text-muted-foreground">{t("contentAdmin.gen.rules")}</p>
        {generate.error && (
          <p role="alert" className="text-sm text-destructive">
            {friendlyError(generate.error)}
          </p>
        )}
        {result && (
          <p role="status" className="text-sm">
            {message(result)}
          </p>
        )}
        <Button type="submit" className="min-h-11 w-full" disabled={generate.isPending}>
          {generate.isPending
            ? t("contentAdmin.gen.writing")
            : generate.error
              ? t("contentAdmin.gen.retry")
              : t("contentAdmin.gen.submit")}
        </Button>
      </form>
    </details>
  );
}
