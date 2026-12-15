import { defineConfig } from "vite-plus";
import { configDefaults } from "vite-plus/test/config";

export default defineConfig({
  test: {
    // Platform integration suites use Node's test runner with their own services.
    // direnv links external Nix dependencies and their upstream test suites here.
    exclude: [
      ...configDefaults.exclude,
      ".direnv/**",
      "infra/pulumi/tests/**",
      "cyber-range/tests/**",
      "cyber-range/supabase/tests/**/*.test.mjs",
      "tracks/ainigma-challenges/**",
    ],
  },
  fmt: {
    ignorePatterns: [
      "tracks/ainigma-challenges/**",
      "**/.agents/**",
      "**/.astro/**",
      "**/.codex/**",
      ".sqlx/**",
      "**/dist/**",
      "**/*.generated.css",
      "cyber-range/client/src/validators.generated.js",
      "**/*.generated.ts",
      "apps/web/src/lib/learning/generated/**",
      "**/database*.types.ts",
      // Nimbus registry components are tracked by exact source hashes.
      "**/docs/src/components/ui/**",
    ],
  },
  lint: {
    ignorePatterns: [
      "tracks/ainigma-challenges/**",
      "**/.agents/**",
      "**/.astro/**",
      "**/.codex/**",
      "**/dist/**",
      "**/*.generated.css",
      "cyber-range/client/src/validators.generated.js",
      "**/database*.types.ts",
      "apps/web/src/lib/learning/generated/**",
      // Edge Functions use Deno's checker and runtime types.
      "supabase/functions/**",
    ],
    jsPlugins: [{ name: "vite-plus", specifier: "vite-plus/oxlint-plugin" }],
    rules: { "vite-plus/prefer-vite-plus-imports": "error" },
    options: { typeAware: true, typeCheck: true },
  },
});
