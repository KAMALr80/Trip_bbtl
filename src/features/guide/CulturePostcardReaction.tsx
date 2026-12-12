import { Link } from "@tanstack/react-router";
import { Heart } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useCulturePostcardHeart } from "@/data/guide";
import { useT } from "@/i18n";
import { useAuth } from "@/lib/auth-context";

export function CulturePostcardReaction({ token }: { token: string }) {
  const t = useT();
  const { user, loading } = useAuth();
  const { reaction, setHeart } = useCulturePostcardHeart(token, user?.id);
  if (loading) return null;
  if (!user)
    return (
      <p className="mt-4 text-sm text-muted-foreground">
        <Link to="/" className="underline">
          {t("guide.postcardSignIn")}
        </Link>{" "}
        {t("guide.postcardReopen")}
      </p>
    );
  return (
    <div className="mt-4">
      <Button
        variant="outline"
        aria-pressed={reaction.data === true}
        disabled={reaction.data == null || setHeart.isPending}
        onClick={() => setHeart.mutate(!reaction.data)}
      >
        <Heart aria-hidden="true" fill={reaction.data ? "currentColor" : "none"} />
        {t("guide.postcardHeart")}
      </Button>
      {(reaction.isError || setHeart.isError) && (
        <p role="alert" className="mt-2 text-sm text-destructive">
          {t("guide.postcardHeartError")}
        </p>
      )}
    </div>
  );
}
