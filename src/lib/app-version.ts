/** The release round. Bump it each round the founder reviews. */
export const APP_RELEASE = "beta-r25";
/** The commit the build came from, stamped by vite.config.ts (git, or Vercel's commit variable). */
const BUILD = import.meta.env["VITE_BUILD_ID"] as string | undefined;
/** Shown on bug reports, sent as the Sentry release and served by /api/public/version, so anyone can
 * tell which build is deployed (e.g. "beta-r25+3f9c2ab"). It was a fixed "beta-r24" for every build. */
export const APP_VERSION = BUILD ? `${APP_RELEASE}+${BUILD}` : APP_RELEASE;

/** Short device label from the browser's user agent (no fingerprinting, just a readable hint). */
export function deviceLabel(ua: string | null | undefined) {
  if (!ua) return "Unknown device";
  const os = /iPhone|iPad/.test(ua)
    ? "iOS"
    : /Android/.test(ua)
      ? "Android"
      : /Mac OS X/.test(ua)
        ? "Mac"
        : /Windows/.test(ua)
          ? "Windows"
          : /Linux/.test(ua)
            ? "Linux"
            : "Other";
  const br =
    /CriOS|Chrome\//.test(ua) && !/Edg\//.test(ua)
      ? "Chrome"
      : /Edg\//.test(ua)
        ? "Edge"
        : /FxiOS|Firefox\//.test(ua)
          ? "Firefox"
          : /Safari\//.test(ua)
            ? "Safari"
            : "Browser";
  return `${os} · ${br}${/Mobile/.test(ua) ? " · phone" : ""}`;
}
