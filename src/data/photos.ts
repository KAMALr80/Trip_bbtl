// Photo Wall photos (trip_photos): the older games keep theirs in trip-photos, the new engine's
// proofs (source "proof") in quest-proofs. Each path is signed from its own bucket; a photo the
// viewer may not see just gets no link.
import { supabase } from "@/integrations/supabase/client";

export type WallPhotoRef = { photo_path: string; source: string };

export const wallPhotoBucket = (source: string) =>
  source === "proof" ? "quest-proofs" : "trip-photos";

export async function signWallPhotos(
  rows: WallPhotoRef[],
  seconds = 3600,
): Promise<Record<string, string>> {
  const byBucket = new Map<string, Set<string>>();
  for (const r of rows) {
    const bucket = wallPhotoBucket(r.source);
    if (!byBucket.has(bucket)) byBucket.set(bucket, new Set());
    byBucket.get(bucket)!.add(r.photo_path);
  }
  const signed = await Promise.all(
    [...byBucket].map(async ([bucket, paths]) => {
      try {
        const { data } = await supabase.storage.from(bucket).createSignedUrls([...paths], seconds);
        return (data ?? []).flatMap((x) =>
          x.path && x.signedUrl ? [[x.path, x.signedUrl] as const] : [],
        );
      } catch {
        return [];
      }
    }),
  );
  return Object.fromEntries(signed.flat());
}
