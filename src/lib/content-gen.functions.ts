import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import {
  GEN_FOCUSES,
  GEN_KINDS,
  GEN_PHASES,
  GEN_ROOMS,
  GEN_TRAVELER_TYPES,
  GEN_VIBES,
  KIND_INFO,
  buildGenContext,
  isAtHomeRoom,
} from "./content-gen";

// C4 (Dec 2026): the Content admin's "Write drafts with AI". Admins only (checked with the caller's own
// session), app-paid through ai_gate, and the request id makes a retried request a no-op. Drafts are
// saved pending; the admin approves them in the same screen before any trip can be dealt them.
const request = z
  .object({
    requestId: z.string().uuid(),
    kind: z.enum(GEN_KINDS),
    room: z.enum(GEN_ROOMS),
    count: z.number().int().min(1).max(10),
    phase: z.enum(GEN_PHASES).nullable(),
    day: z.number().int().min(1).max(60).nullable(),
    destination: z.string().trim().max(80).nullable(),
    culture: z.string().trim().max(60).nullable(),
    focuses: z.array(z.enum(GEN_FOCUSES)).max(4),
    travelerTypes: z.array(z.enum(GEN_TRAVELER_TYPES)).max(3),
    vibe: z.enum(GEN_VIBES).nullable(),
    anyoneUnder18: z.boolean(),
    all21: z.boolean(),
    groupSize: z.number().int().min(1).max(50).nullable(),
    playMode: z.enum(["crew", "solo"]).nullable(),
  })
  .refine((v) => KIND_INFO[v.kind].rooms.includes(v.room), "That kind isn't dealt in this room")
  .refine(
    (v) => (isAtHomeRoom(v.room) ? !!v.culture : !!v.destination),
    "Add the culture (at-home rooms) or the destination (trip rooms)",
  );

export const generateContent = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((value) => request.parse(value))
  .handler(async ({ data, context }) => {
    const { data: admin } = await context.supabase.rpc("is_app_admin");
    if (admin !== true) throw new Error("Admins only");
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
    // What the library already holds for this kind and room: avoid repeating it (library text only).
    const { data: recent } = await supabaseAdmin
      .from("content_items")
      .select("title,body,layer,task_type")
      .eq("kind", data.kind)
      .contains("rooms", [data.room])
      .order("created_at", { ascending: false })
      .limit(30);
    const rows = recent ?? [];
    const ctx = buildGenContext({
      ...data,
      recentLayers: rows.map((r) => r.layer),
      recentTaskTypes: rows.map((r) => r.task_type),
      alreadyUsed: rows.map((r) => (r.title ? `${r.title}: ${r.body}` : r.body)),
    });
    const { runGeneration, serverDeps } = await import("./content-gen.server");
    return runGeneration({
      key: `admin:${data.requestId}`,
      ctx,
      tripId: null,
      userId: context.userId,
      deps: await serverDeps(),
    });
  });
