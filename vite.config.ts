// Explicit Vite config (M0-10). It replaces @lovable.dev/vite-tanstack-config and keeps what that
// wrapper did outside Lovable's sandbox: Tailwind, tsconfig paths, TanStack Start with import
// protection, Nitro (build only) targeting Vercel, React, the @ alias, dedupe and
// VITE_* env injection. Lovable-only pieces (sandbox ports, preview asset proxy, visual-editor
// devtools, document publishing) are dropped.
import tailwindcss from "@tailwindcss/vite";
import { tanstackStart } from "@tanstack/react-start/plugin/vite";
import viteReact from "@vitejs/plugin-react";
import { nitro } from "nitro/vite";
import { execSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { defineConfig, loadEnv, type PluginOption, type UserConfig } from "vite";
import tsConfigPaths from "vite-tsconfig-paths";

export default defineConfig(({ command, mode }) => {
  const plugins: PluginOption[] = [
    tailwindcss(),
    tsConfigPaths({ projects: ["./tsconfig.json"] }),
    tanstackStart({
      // Redirect TanStack Start's bundled server entry to src/server.ts (our SSR error wrapper).
      server: { entry: "server" },
      importProtection: {
        behavior: "error",
        client: { files: ["**/server/**"], specifiers: ["server-only"] },
      },
    }),
  ];
  if (command === "build") {
    // Vercel's Build Output API (.vercel/output); scripts/deploy.sh deploys it with
    // `vercel deploy --prebuilt` (docs/decisions/001-hosting-on-vercel.md).
    plugins.push(nitro({ defaultPreset: "vercel" }));
  }
  plugins.push(viteReact());

  // Make VITE_* values available as import.meta.env.* in the server bundle too.
  const define: Record<string, string> = {};
  for (const [key, value] of Object.entries(loadEnv(mode, process.cwd(), "VITE_"))) {
    define[`import.meta.env.${key}`] = JSON.stringify(value);
  }

  // Which commit this build is (APP_VERSION in src/lib/app-version.ts): VITE_BUILD_ID if set, else
  // Vercel's commit, else the checkout's commit; nothing when there's no git (e.g. a zip).
  define["import.meta.env.VITE_BUILD_ID"] = JSON.stringify(buildId());

  // `bun run build:dev` keeps React's development build, like before.
  const devBuild: UserConfig =
    command === "build" && mode === "development"
      ? {
          environments: {
            client: { define: { "process.env.NODE_ENV": JSON.stringify("development") } },
          },
        }
      : {};

  return {
    ...devBuild,
    define,
    plugins,
    css: { transformer: "lightningcss" },
    resolve: {
      alias: { "@": fileURLToPath(new URL("./src", import.meta.url)) },
      dedupe: [
        "react",
        "react-dom",
        "react/jsx-runtime",
        "react/jsx-dev-runtime",
        "@tanstack/react-query",
        "@tanstack/query-core",
      ],
    },
    optimizeDeps: {
      include: [
        "react",
        "react-dom",
        "react-dom/client",
        "react/jsx-runtime",
        "react/jsx-dev-runtime",
      ],
    },
    server: {
      host: true, // all addresses; "::" fails on hosts without IPv6
      port: 8080,
      // A build writes .vercel/output while the dev server runs; watching it crashes the watcher
      // on Windows (EBUSY). Vite keeps its own default ignores alongside this.
      watch: { ignored: ["**/.output/**", "**/.vercel/**"] },
    },
  };
});

function buildId(): string {
  const given = process.env["VITE_BUILD_ID"] ?? process.env["VERCEL_GIT_COMMIT_SHA"];
  if (given) return given.slice(0, 12);
  try {
    return execSync("git rev-parse --short HEAD", { stdio: ["ignore", "pipe", "ignore"] })
      .toString()
      .trim();
  } catch {
    return "";
  }
}
