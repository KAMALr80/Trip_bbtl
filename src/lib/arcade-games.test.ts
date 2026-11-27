import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { ARCADE_GAME_TITLES } from "./arcade-games";

describe("Games on Flight titles", () => {
  it("match the arcade's games, so Home search finds every one (founder review)", () => {
    const source = readFileSync(
      fileURLToPath(new URL("../features/play/GameArcade.tsx", import.meta.url)),
      "utf8",
    );
    const demos = source.slice(source.indexOf("const demos = ["), source.indexOf("] as const;"));
    const titles = [...demos.matchAll(/^ {4}title: "([^"]+)",$/gm)].map((m) => m[1]);
    expect(titles.length).toBeGreaterThan(10);
    expect(["Mix It Up", ...titles].sort()).toEqual([...ARCADE_GAME_TITLES].sort());
  });
});
