import { createOpenAI } from "@ai-sdk/openai";
import { describe, expect, it, vi } from "vitest";
import { buildGenContext, validateGenerated, type GenDraft } from "./content-gen";
import { PAGE_8, PAGE_8_REPLY } from "./content-gen.fixtures";
import { runGeneration, tripContext, type GenDeps } from "./content-gen.server";

// Mocked provider only: every request goes to a fake fetch, nothing leaves the machine.

/** A Responses API reply with this text, the shape the OpenAI provider parses. */
function responsesReply(text: string) {
  return new Response(
    JSON.stringify({
      id: "resp_test",
      object: "response",
      created_at: 1_765_000_000,
      status: "completed",
      model: "test-model",
      output: [
        {
          type: "message",
          id: "msg_test",
          status: "completed",
          role: "assistant",
          content: [{ type: "output_text", text, annotations: [] }],
        },
      ],
      incomplete_details: null,
      usage: {
        input_tokens: 812,
        input_tokens_details: { cached_tokens: 0 },
        output_tokens: 240,
        output_tokens_details: { reasoning_tokens: 0 },
        total_tokens: 1052,
      },
    }),
    { status: 200, headers: { "content-type": "application/json" } },
  );
}

function fakeProvider(reply: (body: Record<string, unknown>) => Response | Promise<Response>) {
  const bodies: Array<Record<string, unknown>> = [];
  const fetch = async (_url: RequestInfo | URL, init?: RequestInit) => {
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    bodies.push(body);
    return reply(body);
  };
  const provider = createOpenAI({ apiKey: "test", fetch: fetch as typeof globalThis.fetch });
  return { model: { model: provider.responses("test-model"), modelId: "test-model" }, bodies };
}

/** In-memory stand-ins for content_gen_begin / _end / save_generated_content and the AI gate. */
function fakeDeps(model: GenDeps["model"], opts: { budget?: number } = {}) {
  const runs = new Map<
    string,
    { status: string; reason: string | null; added: number; rejected: number }
  >();
  const saved: GenDraft[] = [];
  let budget = opts.budget ?? 10;
  const deps: GenDeps = {
    model,
    begin: async (key) => {
      const run = runs.get(key);
      if (run)
        return {
          state: run.status,
          reason: run.reason,
          added: run.added,
          duplicates: 0,
          rejected: run.rejected,
        };
      runs.set(key, { status: "running", reason: null, added: 0, rejected: 0 });
      return { state: "claimed" };
    },
    end: async (key, status, reason, _usage, rejected) => {
      const run = runs.get(key)!;
      if (run.status === "running")
        Object.assign(run, { status, reason, rejected: run.rejected + rejected });
    },
    save: vi.fn(async (key: string, drafts: GenDraft[]) => {
      let added = 0;
      for (const d of drafts)
        if (!saved.some((s) => s.kind === d.kind && s.body === d.body)) {
          saved.push(d);
          added++;
        }
      runs.get(key)!.added += added;
      return { added, duplicates: drafts.length - added, rejected: 0 };
    }),
    reserve: vi.fn(async () => (budget-- > 0 ? `usage-${budget}` : null)),
    log: vi.fn(async () => undefined),
  };
  return { deps, runs, saved };
}

const ctx = buildGenContext(PAGE_8);

describe("runGeneration with a mocked provider (C4)", () => {
  it("the page-8 request saves the valid drafts once and logs the tokens", async () => {
    const { model, bodies } = fakeProvider(() => responsesReply(PAGE_8_REPLY));
    const { deps, saved } = fakeDeps(model);
    const out = await runGeneration({
      key: "admin:req-0001",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(out).toEqual({ status: "done", added: 4, duplicates: 0, rejected: 4, replay: false });
    expect(saved).toHaveLength(4);
    expect(deps.reserve).toHaveBeenCalledTimes(1);
    expect(deps.reserve).toHaveBeenCalledWith("content_gen", null, "u1");
    expect(deps.log).toHaveBeenCalledWith(
      expect.any(String),
      "test-model",
      expect.objectContaining({ inputTokens: 812, outputTokens: 240 }),
    );
    // What reached the provider: the rules as instructions, the context as JSON data, nothing stored.
    expect(bodies).toHaveLength(1);
    const sent = JSON.stringify(bodies[0]);
    expect(sent).toContain("every layer of the culture");
    expect(sent).toContain("Pre-Flight day 2");
    expect(sent).toContain('\\"culture\\":\\"Japan\\"');
    expect(bodies[0]!["store"]).toBe(false);
  });

  it("a retry with the same key replays the result: no second reservation, call or save", async () => {
    const { model, bodies } = fakeProvider(() => responsesReply(PAGE_8_REPLY));
    const { deps } = fakeDeps(model);
    await runGeneration({ key: "admin:req-0002", ctx, tripId: null, userId: "u1", deps });
    const again = await runGeneration({
      key: "admin:req-0002",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(again).toMatchObject({ status: "done", added: 4, replay: true });
    expect(bodies).toHaveLength(1);
    expect(deps.reserve).toHaveBeenCalledTimes(1);
    expect(deps.save).toHaveBeenCalledTimes(1);
  });

  it("two top-ups at once with the same key reserve and call once", async () => {
    let release: () => void = () => undefined;
    const gate = new Promise<void>((r) => (release = r));
    const { model, bodies } = fakeProvider(async () => {
      await gate;
      return responsesReply(PAGE_8_REPLY);
    });
    const { deps } = fakeDeps(model);
    const key = "topup:trip-1:answer_card:1";
    const a = runGeneration({ key, ctx, tripId: "trip-1", userId: "u1", deps });
    const b = runGeneration({ key, ctx, tripId: "trip-1", userId: "u2", deps });
    expect(await b).toEqual({ status: "running", replay: true });
    release();
    expect(await a).toMatchObject({ status: "done", added: 4 });
    expect(bodies).toHaveLength(1);
    expect(deps.reserve).toHaveBeenCalledTimes(1);
  });

  it("a second run that writes the same text adds nothing new", async () => {
    const { model } = fakeProvider(() => responsesReply(PAGE_8_REPLY));
    const { deps, saved } = fakeDeps(model);
    await runGeneration({ key: "admin:req-0003", ctx, tripId: null, userId: "u1", deps });
    const second = await runGeneration({
      key: "admin:req-0004",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(second).toMatchObject({ status: "done", added: 0, duplicates: 4 });
    expect(saved).toHaveLength(4);
  });
});

describe("falls back to the starter content (nothing saved)", () => {
  it("when AI isn't configured: no reservation", async () => {
    const { deps } = fakeDeps(null);
    const out = await runGeneration({
      key: "admin:req-0101",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(out).toMatchObject({ status: "fallback", reason: "unavailable", added: 0 });
    expect(deps.reserve).not.toHaveBeenCalled();
    expect(deps.save).not.toHaveBeenCalled();
  });

  it("when the budget or the AI switch says no: the model isn't called", async () => {
    const { model, bodies } = fakeProvider(() => responsesReply(PAGE_8_REPLY));
    const { deps } = fakeDeps(model, { budget: 0 });
    const out = await runGeneration({
      key: "admin:req-0102",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(out).toMatchObject({ status: "fallback", reason: "budget" });
    expect(bodies).toHaveLength(0);
    expect(deps.save).not.toHaveBeenCalled();
  });

  it("when the provider hangs past the timeout", async () => {
    // This provider never answers; the abort signal ends the call.
    const hanging = createOpenAI({
      apiKey: "test",
      fetch: ((_u: RequestInfo | URL, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) =>
          init?.signal?.addEventListener("abort", () =>
            reject(new DOMException("The operation timed out.", "TimeoutError")),
          ),
        )) as typeof globalThis.fetch,
    });
    const { deps } = fakeDeps({ model: hanging.responses("test-model"), modelId: "test-model" });
    const out = await runGeneration({
      key: "admin:req-0103",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
      timeoutMs: 30,
    });
    expect(out).toMatchObject({ status: "fallback", reason: "timeout" });
    expect(deps.save).not.toHaveBeenCalled();
  });

  it("when the provider fails", async () => {
    const { model } = fakeProvider(
      () =>
        new Response(JSON.stringify({ error: { message: "busy" } }), {
          status: 503,
          headers: { "content-type": "application/json" },
        }),
    );
    const { deps } = fakeDeps(model);
    const out = await runGeneration({
      key: "admin:req-0104",
      ctx,
      tripId: null,
      userId: "u1",
      deps,
    });
    expect(out).toMatchObject({ status: "fallback", reason: "error" });
    expect(deps.save).not.toHaveBeenCalled();
  }, 20_000);

  it("when the reply isn't usable JSON or every item is refused", async () => {
    for (const [i, text] of [
      "Sorry, I can't help with that.",
      JSON.stringify({
        items: [{ body: "Which beer would you pick?", layer: "food", task_type: "share" }],
      }),
    ].entries()) {
      const { model } = fakeProvider(() => responsesReply(text));
      const { deps, runs } = fakeDeps(model);
      const key = `admin:req-020${i}`;
      const out = await runGeneration({ key, ctx, tripId: null, userId: "u1", deps });
      expect(out).toMatchObject({ status: "fallback", reason: "invalid", added: 0 });
      expect(deps.save).not.toHaveBeenCalled();
      expect(runs.get(key)!.status).toBe("fallback");
    }
  });
});

describe("tripContext", () => {
  it("builds the request from the trip's data and library text, never players' answers", () => {
    const ctx = tripContext(
      {
        room: "explore_culture",
        at_home: true,
        play_mode: "crew",
        phase: "preflight",
        day: 2,
        destination: null,
        cultures: ["Japan"],
        focuses: ["food", "language"],
        traveler_types: [],
        vibe: "party",
        has_minors: false,
        group_size: 4,
        archived: false,
        sandbox: false,
        needs: [{ kind: "answer_card", left: 1, unfilled: 2, pending: 0 }],
        recent: [
          {
            kind: "answer_card",
            text: "What Japanese word would you love to use every day?",
            layer: "language",
            task_type: "share",
          },
          {
            kind: "daily_discovery",
            text: "Japan has more than 6,800 islands.",
            layer: "nature",
            task_type: "learn",
          },
        ],
      },
      "answer_card",
    );
    expect(ctx).toMatchObject({
      room: "explore_culture",
      atHome: true,
      culture: "Japan",
      phase: "preflight",
      day: 2,
      groupSize: 4,
      all21: false,
      recentLayers: ["language"],
      recentTaskTypes: ["share"],
      alreadyUsed: ["What Japanese word would you love to use every day?"],
    });
  });
  it("sends the history of the kind it writes, even when other kinds were dealt later (PDF p.8)", () => {
    const later = Array.from({ length: 40 }, (_, i) => ({
      kind: "airport_mission",
      text: `Airport mission ${i + 1}`,
      layer: "landmarks",
      task_type: "find",
    }));
    const answers = Array.from({ length: 45 }, (_, i) => ({
      kind: "answer_card",
      text: `Answer card question ${i + 1}?`,
      layer: i % 2 ? "food" : "language",
      task_type: i % 2 ? "share" : "reflect",
    }));
    const ctx = tripContext(
      {
        room: "trip",
        at_home: false,
        play_mode: "crew",
        phase: "preflight",
        day: 3,
        destination: "Lisbon, Portugal",
        cultures: ["PT"],
        focuses: [],
        traveler_types: [],
        vibe: "chill",
        has_minors: false,
        group_size: 12,
        archived: false,
        sandbox: false,
        needs: [{ kind: "answer_card", left: 0, unfilled: 0, pending: 0 }],
        recent: [...later, ...answers],
      },
      "answer_card",
    );
    expect(ctx.alreadyUsed).toEqual(answers.map((a) => a.text));
    expect(ctx.recentTaskTypes).toEqual(["reflect", "share"]);
    expect(ctx.recentLayers).toEqual(["language", "food"]);
    expect(
      validateGenerated(
        JSON.stringify([
          {
            title: "A different title",
            body: answers[44]!.text,
            layer: "food",
            task_type: "reflect",
          },
        ]),
        ctx,
      ).rejected,
    ).toEqual([{ index: 0, reason: "duplicate" }]);
  });
});
