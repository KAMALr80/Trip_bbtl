import { describe, expect, it } from "vitest";
import { publicGuideTitle } from "./guide-title";

describe("public guide heading (PDF p.5 Showcase / wrap, Q43(b))", () => {
  it('reads "Your guide to [place]" with the saved destination', () => {
    expect(
      publicGuideTitle({ room: "window_seat", title: "Lisbon Solo", place: "Lisbon, Portugal" }),
    ).toBe("Your guide to Lisbon, Portugal");
  });
  it("falls back to a readable title when an older trip has no place", () => {
    expect(publicGuideTitle({ room: "window_seat", title: "Old trip", place: "  " })).toBe(
      "Your travel guide",
    );
    expect(publicGuideTitle({ room: "trip", title: "Old trip", place: null })).toBe(
      "Your travel guide",
    );
  });
  it("keeps a solo at-home room's showcase page as it was", () => {
    expect(publicGuideTitle({ room: "show_culture", title: "Mexico Showcase", place: "MX" })).toBe(
      "Mexico Showcase · showcase",
    );
  });
});
