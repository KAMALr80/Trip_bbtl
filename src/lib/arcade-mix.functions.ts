import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import { generateArcadeMix } from "./arcade-mix.server";
import { spendAiQuota } from "./ai-quota.server";
import { arcadeThemeMax, normalizeArcadeTheme } from "./arcade-theme";

/** The request: the credit trip and an optional culture / place theme (Dec 2026 add-on; absent or
 * blank = the usual mix). The schema is built per call, not at import: this module is also in the
 * browser bundle, where building a zod schema at load trips the CSP's no-eval rule. */
export function parseArcadeMixInput(value: unknown) {
  return z
    .object({
      tripId: z.string().uuid().nullable(),
      theme: z
        .string()
        .max(arcadeThemeMax * 2)
        .nullable()
        .optional(),
    })
    .parse(value);
}

export const arcadeMix = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((value) => parseArcadeMixInput(value))
  .handler(async ({ data, context }) => {
    // Checked before any quota is spent, so a refused theme costs nothing.
    const theme = normalizeArcadeTheme(data.theme);
    // Same single AI path as every other feature; "arcade_mix" applies the existing mix rules (3 free, then 1 credit, daily cap).
    const log = await spendAiQuota(context.supabase, "arcade_mix", data.tripId);
    const { text, usage, modelId } = await generateArcadeMix(theme);
    await log(modelId, usage);
    return text;
  });
