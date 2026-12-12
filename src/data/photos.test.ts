import { describe, expect, it, vi } from "vitest";

const signed = vi.fn(async (paths: string[]) => ({
  data: paths.map((path) => ({ path, signedUrl: `signed:${path}` })),
}));
const from = vi.fn((_bucket: string) => ({
  createSignedUrls: (paths: string[]) => signed(paths),
}));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { storage: { from } } }));

const { signWallPhotos, wallPhotoBucket } = await import("./photos");

describe("Photo Wall photos (QA R-03)", () => {
  it("opens the new engine's quest photos from quest-proofs, older games from trip-photos", () => {
    expect(wallPhotoBucket("proof")).toBe("quest-proofs");
    expect(wallPhotoBucket("bingo")).toBe("trip-photos");
  });

  it("signs each photo from its own bucket, once", async () => {
    const urls = await signWallPhotos([
      { photo_path: "t/u/a.jpg", source: "proof" },
      { photo_path: "t/u/a.jpg", source: "proof" },
      { photo_path: "t/u/b.jpg", source: "quest" },
    ]);
    expect(from).toHaveBeenCalledWith("quest-proofs");
    expect(from).toHaveBeenCalledWith("trip-photos");
    expect(signed).toHaveBeenCalledWith(["t/u/a.jpg"]);
    expect(urls).toEqual({ "t/u/a.jpg": "signed:t/u/a.jpg", "t/u/b.jpg": "signed:t/u/b.jpg" });
  });
});
