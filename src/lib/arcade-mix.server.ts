import { aiRequestLimits, getAiModel } from "@/integrations/ai/index.server";
import { generateText } from "ai";
import { arcadeMixRequest } from "./arcade-theme";
import { safeContent } from "./content-rules";

/** One Mix It Up sample game, optionally themed on a place or culture (see arcade-theme.ts). */
export async function generateArcadeMix(theme: string | null = null) {
  const ai = getAiModel();
  if (!ai) throw new Error("AI mixes are unavailable right now. Try the sample cards instead.");
  const { instructions, content } = arcadeMixRequest(theme);
  const result = await generateText({
    ...aiRequestLimits(),
    model: ai.model,
    instructions,
    messages: [{ role: "user", content }],
    providerOptions: { openai: { store: false } },
  });
  const text = result.text.slice(0, 700);
  // A themed mix is checked like other generated content; the plain mix is unchanged.
  if (theme && !safeContent(text)) throw new Error("That mix didn't come out right. Try again.");
  return { text, usage: result.usage, modelId: ai.modelId };
}
