import { defineConfig } from "vite-plus";

export default defineConfig({
  fmt: {
    ignorePatterns: [
      "**/.agents/**",
      "**/.astro/**",
      "**/.codex/**",
      "**/dist/**",
      "**/*.generated.css",
      "**/*.generated.ts",
      "apps/web/src/lib/learning/generated/**",
      "**/database*.types.ts",
      // SQL include fixtures require line boundaries for psql commands and comments.
      "**/tests/fixtures/*.inc",
      // Nimbus registry components are tracked by exact source hashes.
      "**/docs/src/components/ui/**",
    ],
  },
  lint: {
    ignorePatterns: [
      "**/.agents/**",
      "**/.astro/**",
      "**/.codex/**",
      "**/dist/**",
      "**/*.generated.css",
      "**/database*.types.ts",
      "apps/web/src/lib/learning/generated/**",
    ],
    jsPlugins: [{ name: "vite-plus", specifier: "vite-plus/oxlint-plugin" }],
    rules: { "vite-plus/prefer-vite-plus-imports": "error" },
    options: { typeAware: true, typeCheck: true },
  },
});
