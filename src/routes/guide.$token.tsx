import { createFileRoute } from "@tanstack/react-router";
import { isShowcaseRoom, publicGuideTitle } from "@/features/guide/guide-title";
import { GuideDays } from "@/features/guide/TripGuide";
import { CulturePostcardReaction } from "@/features/guide/CulturePostcardReaction";
import { useT } from "@/i18n";
import { loadPublicGuide } from "@/lib/guide.functions";
import { friendlyRange } from "@/lib/trip-dates";

// Published guides and showcases can be read without signing in.
export const Route = createFileRoute("/guide/$token")({
  loader: ({ params }) => loadPublicGuide({ data: { token: params.token } }).catch(() => null),
  head: ({ loaderData }) => {
    const title = loaderData
      ? `${publicGuideTitle(loaderData)} | TripJunkies™`
      : "Guide | TripJunkies™";
    return {
      meta: [
        { title },
        {
          name: "description",
          content: loaderData ? `A travel guide to ${loaderData.place}.` : "",
        },
        { property: "og:title", content: title },
        { name: "robots", content: "noindex" },
      ],
    };
  },
  component: PublicGuide,
});

function PublicGuide() {
  const t = useT();
  const guide = Route.useLoaderData();
  const { token } = Route.useParams();
  return (
    <main className="min-h-dvh mx-auto max-w-lg px-[18px] pb-16 pt-8 text-foreground">
      {!guide ? (
        <p className="text-sm">{t("guide.publicMissing")}</p>
      ) : (
        <>
          <h1 className="font-display text-3xl font-extrabold">{publicGuideTitle(guide)}</h1>
          <p className="text-sm text-muted-foreground mt-1">
            {/* The heading names the place for a travel guide, so the line under it names the trip. */}
            {isShowcaseRoom(guide.room) ? guide.place : guide.title} ·{" "}
            {friendlyRange(guide.startDate, guide.endDate)}
          </p>
          <GuideDays items={guide.items} startDate={guide.startDate} />
          {guide.room === "show_culture" && <CulturePostcardReaction token={token} />}
        </>
      )}
      <p className="text-xs text-muted-foreground mt-10 text-center">{t("guide.publicFooter")}</p>
    </main>
  );
}
