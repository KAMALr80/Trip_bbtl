// The heading of the public, shareable guide (/guide/$token). Window Seat's guide is "Your guide to
// [place]" (content guide, physical PDF page 5, Showcase / wrap; Q43(b)), with the saved destination;
// a solo at-home room's page stays its showcase. In the app the entry point keeps its plain label
// ("Shared guide").
import { t } from "@/i18n";

export const isShowcaseRoom = (room: string | null | undefined) =>
  room === "explore_culture" || room === "show_culture";

export function publicGuideTitle(guide: {
  room: string | null | undefined;
  title: string;
  place: string | null | undefined;
}): string {
  if (isShowcaseRoom(guide.room)) return t("guide.publicShowcase", { title: guide.title });
  const place = guide.place?.trim();
  // Every trip saves a destination today; an older row without one still gets a readable title.
  return place ? t("guide.publicTitle", { place }) : t("guide.publicTitleNoPlace");
}
