// C4 (Dec 2026): calls the model for schedule-engine content and saves the drafts as pending.
// Order per request: claim the run (content_gen_begin) → reserve the app-paid AI call (ai_gate via
// ai_reserve_server) → one model call with a timeout → validate (content-gen.ts) → save
// (save_generated_content re-checks and forces pending) → close the run. A second request with the
// same key gets the stored result and never reserves or saves again. Whenever the model is off, over
// budget, slow, failing or returns nothing usable, nothing is saved and the schedule keeps dealing
// the starter content it already has (pick_content only deals active, reviewed-or-curated rows).
import type { LanguageModel } from "ai";
import {
  buildGenContext,
  genInstructions,
  genUserMessage,
  validateGenerated,
  type GenContext,
  type GenDraft,
  type GenKind,
} from "./content-gen";

export const CONTENT_GEN_TIMEOUT_MS = 45_000;
/** A trip pool with fewer unused items than this asks for more (unless drafts already wait for review). */
export const LOW_POOL = 3;
export const MAX_PENDING = 6;
const TOPUP_WINDOW_MS = 6 * 3600 * 1000;

export type GenReason = "unavailable" | "budget" | "timeout" | "error" | "invalid" | "archived";
export type GenOutcome =
  | { status: "done"; added: number; duplicates: number; rejected: number; replay: boolean }
  | {
      status: "fallback";
      reason: GenReason;
      added: 0;
      duplicates: 0;
      rejected: number;
      replay: boolean;
    }
  | { status: "running"; replay: true };

type Usage = { inputTokens?: number | undefined; outputTokens?: number | undefined } | undefined;
type Claim = {
  state: string;
  reason?: string | null;
  added?: number;
  duplicates?: number;
  rejected?: number;
};

/** Everything runGeneration touches outside itself, so tests can run it with fakes. */
export type GenDeps = {
  model: { model: LanguageModel; modelId: string } | null;
  begin: (
    key: string,
    kind: GenKind,
    tripId: string | null,
    userId: string | null,
  ) => Promise<Claim>;
  end: (
    key: string,
    status: "done" | "fallback",
    reason: GenReason | null,
    usageId: string | null,
    rejected: number,
  ) => Promise<void>;
  save: (
    key: string,
    drafts: GenDraft[],
  ) => Promise<{ added: number; duplicates: number; rejected: number }>;
  reserve: (kind: string, tripId: string | null, userId: string | null) => Promise<string | null>;
  log: (usageId: string, modelId: string, usage: Usage) => Promise<void>;
};

const looksLikeTimeout = (e: unknown) => {
  const parts: string[] = [];
  let cur: unknown = e;
  for (let i = 0; i < 4 && cur; i++) {
    if (cur instanceof Error) parts.push(cur.name, cur.message);
    else parts.push(String(cur));
    cur =
      (cur as { cause?: unknown; lastError?: unknown }).lastError ??
      (cur as { cause?: unknown }).cause;
  }
  return /timeout|timed out|abort/i.test(parts.join(" "));
};

/** One model call. Throws on a provider error or the timeout. */
export async function askModel(model: LanguageModel, ctx: GenContext, timeoutMs: number) {
  const { generateText } = await import("ai");
  const { aiRequestLimits } = await import("@/integrations/ai/index.server");
  const result = await generateText({
    ...aiRequestLimits(timeoutMs),
    model,
    system: genInstructions(ctx),
    messages: [{ role: "user", content: genUserMessage(ctx) }],
    providerOptions: { openai: { forceReasoning: true, reasoningEffort: "low", store: false } },
  });
  return { text: result.text, usage: result.usage as Usage };
}

export async function runGeneration(opts: {
  key: string;
  ctx: GenContext;
  tripId: string | null;
  userId: string | null;
  deps: GenDeps;
  timeoutMs?: number;
}): Promise<GenOutcome> {
  const { key, ctx, tripId, userId, deps } = opts;
  let claim: Claim;
  try {
    claim = await deps.begin(key, ctx.kind, tripId, userId);
  } catch {
    return {
      status: "fallback",
      reason: "error",
      added: 0,
      duplicates: 0,
      rejected: 0,
      replay: false,
    };
  }
  if (claim.state === "running") return { status: "running", replay: true };
  if (claim.state === "done")
    return {
      status: "done",
      added: claim.added ?? 0,
      duplicates: claim.duplicates ?? 0,
      rejected: claim.rejected ?? 0,
      replay: true,
    };
  if (claim.state !== "claimed")
    return {
      status: "fallback",
      reason: (claim.reason as GenReason | null) ?? "error",
      added: 0,
      duplicates: 0,
      rejected: claim.rejected ?? 0,
      replay: claim.reason !== "archived",
    };

  const fallback = async (
    reason: GenReason,
    usageId: string | null = null,
    rejected = 0,
  ): Promise<GenOutcome> => {
    await deps.end(key, "fallback", reason, usageId, rejected).catch(() => undefined);
    return { status: "fallback", reason, added: 0, duplicates: 0, rejected, replay: false };
  };

  if (!deps.model) return fallback("unavailable");
  const usageId = await deps.reserve("content_gen", tripId, userId).catch(() => null);
  if (!usageId) return fallback("budget");
  let reply: string;
  try {
    const result = await askModel(deps.model.model, ctx, opts.timeoutMs ?? CONTENT_GEN_TIMEOUT_MS);
    await deps.log(usageId, deps.model.modelId, result.usage).catch(() => undefined);
    reply = result.text;
  } catch (e) {
    return fallback(looksLikeTimeout(e) ? "timeout" : "error", usageId);
  }
  const { drafts, rejected } = validateGenerated(reply, ctx);
  if (!drafts.length) return fallback("invalid", usageId, rejected.length);
  try {
    const saved = await deps.save(key, drafts);
    await deps.end(key, "done", null, usageId, rejected.length);
    return {
      status: "done",
      added: saved.added,
      duplicates: saved.duplicates,
      rejected: saved.rejected + rejected.length,
      replay: false,
    };
  } catch {
    return fallback("error", usageId, rejected.length);
  }
}

/** The real dependencies: the service-role client, the app-paid AI gate and the configured model. */
export async function serverDeps(): Promise<GenDeps> {
  const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
  const { rpcOn } = await import("@/data/rpc-core");
  const { getAiModel } = await import("@/integrations/ai/index.server");
  const { reserveAppAi, logAppAi } = await import("./ai-quota.server");
  return {
    model: getAiModel(),
    begin: async (key, kind, tripId, userId) => {
      const { data, error } = await rpcOn(supabaseAdmin, "content_gen_begin", {
        p_key: key,
        p_kind: kind,
        p_trip: tripId,
        p_user: userId,
      });
      if (error) throw new Error(error.message);
      return data as Claim;
    },
    end: async (key, status, reason, usageId, rejected) => {
      const { error } = await rpcOn(supabaseAdmin, "content_gen_end", {
        p_key: key,
        p_status: status,
        p_reason: reason,
        p_usage: usageId,
        p_rejected: rejected,
      });
      if (error) throw new Error(error.message);
    },
    save: async (key, drafts) => {
      const { data, error } = await rpcOn(supabaseAdmin, "save_generated_content", {
        p_key: key,
        p_items: drafts,
      });
      if (error) throw new Error(error.message);
      return data as { added: number; duplicates: number; rejected: number };
    },
    reserve: reserveAppAi,
    log: logAppAi,
  };
}

type Needs = {
  room: string;
  at_home: boolean;
  play_mode: string | null;
  phase: string | null;
  day: number | null;
  destination: string | null;
  cultures: string[];
  focuses: string[];
  traveler_types: string[];
  vibe: string | null;
  has_minors: boolean;
  group_size: number;
  archived: boolean;
  sandbox: boolean;
  needs: { kind: string; left: number; unfilled: number; pending: number }[];
  recent: { kind: string; text: string; layer: string | null; task_type: string | null }[];
};

/** Builds the generator context from content_gen_needs (trip data and library text only). The history
 * is what the trip's players were already dealt of this kind (newest first; PDF p.8 "what
 * each player already got", "nobody gets the same kind of task twice"). */
export function tripContext(n: Needs, kind: GenKind): GenContext {
  const same = n.recent.filter((r) => r.kind === kind);
  return buildGenContext({
    kind,
    count: 6,
    room: n.room,
    playMode: n.play_mode,
    phase: n.phase,
    day: n.day,
    destination: n.destination,
    culture: n.cultures[0] ?? null,
    focuses: n.focuses,
    travelerTypes: n.traveler_types,
    vibe: n.vibe,
    anyoneUnder18: n.has_minors,
    all21: false,
    groupSize: n.group_size,
    recentLayers: same.map((r) => r.layer),
    recentTaskTypes: same.map((r) => r.task_type),
    alreadyUsed: same.map((r) => r.text),
  });
}

/**
 * The schedule engine's top-up: when one of the trip's pools runs low, write drafts for it (one kind
 * per call, at most once per trip, kind and 6-hour window). Drafts wait for admin review; until
 * then, and whenever generation can't run, the trip keeps playing its starter content.
 */
export async function topUpScheduleContent(
  tripId: string,
  userId: string,
  deps?: GenDeps,
): Promise<GenOutcome | null> {
  const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
  const { rpcOn } = await import("@/data/rpc-core");
  const { data, error } = await rpcOn(supabaseAdmin, "content_gen_needs", { p_trip: tripId });
  if (error || !data) return null;
  const n = data as unknown as Needs;
  if (n.archived || n.sandbox) return null;
  const need = n.needs.find(
    (x) => (x.unfilled > 0 || x.left < LOW_POOL) && x.pending < MAX_PENDING,
  );
  if (!need) return null;
  let ctx: GenContext;
  try {
    ctx = tripContext(n, need.kind as GenKind);
  } catch {
    return null;
  }
  const bucket = Math.floor(Date.now() / TOPUP_WINDOW_MS);
  return runGeneration({
    key: `topup:${tripId}:${need.kind}:${bucket}`,
    ctx,
    tripId,
    userId,
    deps: deps ?? (await serverDeps()),
  });
}
