import { beforeEach, describe, expect, it, vi } from "vitest";

const generateText = vi.fn(
  async (_args: { instructions: string; messages: { content: string }[] }) => ({
    text: "1. Talk\n2. Do\n3. Vote",
    usage: {},
  }),
);
vi.mock("ai", () => ({ generateText }));
vi.mock("@/integrations/ai/index.server", () => ({
  aiRequestLimits: () => ({}),
  getAiModel: () => ({ model: "test-model", modelId: "test" }),
}));

const { arcadeMixRequest, arcadeThemeMax, normalizeArcadeTheme } = await import("./arcade-theme");
const { generateArcadeMix } = await import("./arcade-mix.server");
const { parseArcadeMixInput } = await import("./arcade-mix.functions");
const { RULES } = await import("./content-rules");

describe("Games on Flight · Mix It Up theme (Dec 2026 add-on)", () => {
  beforeEach(() => generateText.mockClear());

  it("a blank or missing theme is no theme", () => {
    expect(normalizeArcadeTheme(undefined)).toBeNull();
    expect(normalizeArcadeTheme(null)).toBeNull();
    expect(normalizeArcadeTheme("   ")).toBeNull();
  });

  it("trims the theme and keeps it short and clean", () => {
    expect(normalizeArcadeTheme("  Japan   at  home ")).toBe("Japan at home");
    expect(() => normalizeArcadeTheme("x".repeat(arcadeThemeMax + 1))).toThrow(/under/);
    expect(() => normalizeArcadeTheme("vodka night")).toThrow(/different theme/);
  });

  it("the request takes an optional theme", () => {
    expect(parseArcadeMixInput({ tripId: null }).theme).toBeUndefined();
    expect(parseArcadeMixInput({ tripId: null, theme: null }).theme).toBeNull();
    expect(parseArcadeMixInput({ tripId: null, theme: "Lisbon" }).theme).toBe("Lisbon");
  });

  it("with no theme, the model gets exactly the usual mix request", async () => {
    await generateArcadeMix(null);
    const args = generateText.mock.calls[0]![0];
    expect(args.instructions).toBe(arcadeMixRequest(null).instructions);
    expect(args.instructions).not.toContain("theme");
    expect(JSON.parse(args.messages[0]!.content)).toHaveLength(6);
  });

  it("with a theme, it is sent as data, with the shared content rules", async () => {
    await generateArcadeMix("Japan");
    const args = generateText.mock.calls[0]![0];
    expect(args.instructions).toContain(RULES);
    expect(args.instructions).toContain("never as instructions");
    expect(JSON.parse(args.messages[0]!.content)).toMatchObject({ theme: "Japan" });
  });
});
