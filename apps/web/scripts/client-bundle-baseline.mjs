import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { gzipSync } from "node:zlib";

const webRoot = fileURLToPath(new URL("../", import.meta.url));
const clientDirectory = join(webRoot, "dist/client/_astro");
const serverDirectory = join(webRoot, "dist/server");
const baselineFile = join(webRoot, "baselines/client-bundles.json");

const componentEntries = {
  DashboardAgenda: "/src/components/islands/DashboardAgenda.tsx",
  FlagChallengeIsland: "/src/components/islands/FlagChallengeIsland.tsx",
  HeaderControls: "/src/components/shell/HeaderControls.tsx",
  LearningNavigation: "/src/components/shell/LearningNavigation.tsx",
  MultipartLabIsland: "/src/components/islands/MultipartLabIsland.tsx",
};

// Authenticated SSR output needs a live session, so route entrypoints stay explicit and reviewable.
// The Astro manifest supplies their hashed filenames; the import graph and byte totals are derived.
const profiles = [
  {
    id: "about",
    route: "/about/",
    entries: ["HeaderControls"],
    clientRouter: false,
  },
  {
    id: "anonymousHome",
    route: "/ (anonymous)",
    entries: ["HeaderControls"],
    clientRouter: false,
  },
  {
    id: "authenticatedDesk",
    route: "/desk/ (authenticated)",
    entries: ["HeaderControls", "LearningNavigation", "DashboardAgenda"],
    clientRouter: true,
  },
  {
    id: "challengePage",
    route: "/courses/test-course-a-local/week-01/packet-traces/",
    entries: ["HeaderControls", "LearningNavigation", "MultipartLabIsland", "FlagChallengeIsland"],
    clientRouter: true,
  },
];

function fail(message) {
  throw new Error(`${message}\nRun \`vp run build\` from apps/web before capturing the baseline.`);
}

function filesUnder(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    return entry.isDirectory() ? filesUnder(path) : [path];
  });
}

function readBuildManifest() {
  if (!existsSync(serverDirectory)) fail(`Missing ${serverDirectory}.`);
  const prefix = "var _manifest = deserializeManifest(";
  const manifests = filesUnder(serverDirectory).flatMap((file) => {
    if (!file.endsWith(".mjs")) return [];
    const source = readFileSync(file, "utf8");
    const start = source.indexOf(prefix);
    if (start < 0) return [];
    const end = source.indexOf(");\nvar manifestRoutes", start);
    if (end < 0) fail(`Found an unrecognized serialized build manifest in ${file}.`);
    return [source.slice(start + prefix.length, end)];
  });
  if (manifests.length !== 1) {
    fail(`Expected one serialized Astro build manifest, found ${manifests.length}.`);
  }
  return JSON.parse(manifests[0]);
}

function findEntry(entryModules, suffix) {
  const matches = Object.entries(entryModules).filter(([source]) => source.endsWith(suffix));
  if (matches.length !== 1) {
    fail(`Expected one build entry ending in ${suffix}, found ${matches.length}.`);
  }
  return matches[0][1];
}

function toClientFile(assetPath) {
  const file = join(webRoot, "dist/client", assetPath);
  if (!existsSync(file)) fail(`Build manifest references missing client asset ${assetPath}.`);
  return file;
}

function clientEntries(manifest, profile) {
  const entries = profile.entries.map((name) => {
    const source = componentEntries[name];
    if (!source) fail(`Unknown route entrypoint ${name}.`);
    return toClientFile(findEntry(manifest.entryModules, source));
  });
  entries.push(toClientFile(findEntry(manifest.entryModules, "@astrojs/react/client.js")));
  if (profile.clientRouter) {
    entries.push(
      toClientFile(
        findEntry(
          manifest.entryModules,
          "astro/components/ClientRouter.astro?astro&type=script&index=0&lang.ts",
        ),
      ),
    );
  }
  return entries;
}

const staticImportPattern = /(?:from\s*|import\s*)["'`](\.\/[^"'`]+\.js)["'`]/g;
const dynamicImportPattern = /import\(\s*["'`](\.\/[^"'`]+\.js)["'`]\s*\)/g;

function imports(file, pattern) {
  const source = readFileSync(file, "utf8");
  return [...source.matchAll(pattern)].map((match) => join(dirname(file), match[1]));
}

function staticClosure(roots) {
  const discovered = new Set();
  const pending = [...roots];
  while (pending.length > 0) {
    const file = pending.pop();
    if (!file || discovered.has(file)) continue;
    if (!existsSync(file)) fail(`Client chunk imports missing file ${file}.`);
    discovered.add(file);
    pending.push(...imports(file, staticImportPattern));
  }
  return discovered;
}

function completeGraph(initial) {
  const all = new Set(initial);
  let frontier = [...initial];
  while (frontier.length > 0) {
    const dynamicRoots = new Set(frontier.flatMap((file) => imports(file, dynamicImportPattern)));
    const next = staticClosure([...dynamicRoots]).difference(all);
    if (next.size === 0) break;
    next.forEach((file) => all.add(file));
    frontier = [...next];
  }
  return all;
}

function normalizedChunkName(file) {
  return file.slice(clientDirectory.length + 1).replace(/\.[A-Za-z0-9_-]{8}\.js$/, ".js");
}

function sizeReport(files) {
  const chunks = [...files]
    .map((file) => {
      const contents = readFileSync(file);
      return {
        name: normalizedChunkName(file),
        rawBytes: contents.byteLength,
        gzipBytes: gzipSync(contents).byteLength,
      };
    })
    .sort((left, right) => left.name.localeCompare(right.name) || left.rawBytes - right.rawBytes);

  return {
    chunkCount: chunks.length,
    rawBytes: chunks.reduce((total, chunk) => total + chunk.rawBytes, 0),
    gzipBytes: chunks.reduce((total, chunk) => total + chunk.gzipBytes, 0),
    chunks: chunks.map((chunk) => chunk.name),
  };
}

function createReport() {
  if (!existsSync(clientDirectory) || readdirSync(clientDirectory).length === 0) {
    fail(`Missing production client assets in ${clientDirectory}.`);
  }
  const manifest = readBuildManifest();
  return {
    schemaVersion: 1,
    generatedBy: "scripts/client-bundle-baseline.mjs",
    profiles: Object.fromEntries(
      profiles.map((profile) => {
        const initialFiles = staticClosure(clientEntries(manifest, profile));
        const completeFiles = completeGraph(initialFiles);
        return [
          profile.id,
          {
            route: profile.route,
            entries: profile.entries,
            initial: sizeReport(initialFiles),
            deferred: sizeReport(completeFiles.difference(initialFiles)),
          },
        ];
      }),
    ),
  };
}

const serialized = `${JSON.stringify(createReport(), null, 2)}\n`;
const mode = process.argv[2] ?? "--print";

if (mode === "--write") {
  mkdirSync(dirname(baselineFile), { recursive: true });
  writeFileSync(baselineFile, serialized);
  console.log(`wrote ${baselineFile}`);
} else if (mode === "--check") {
  if (!existsSync(baselineFile)) fail(`Missing ${baselineFile}.`);
  const recorded = JSON.parse(readFileSync(baselineFile, "utf8"));
  if (JSON.stringify(recorded) !== JSON.stringify(JSON.parse(serialized))) {
    throw new Error(
      `Client bundle baseline changed. Inspect \`node scripts/client-bundle-baseline.mjs\`, then accept it with \`node scripts/client-bundle-baseline.mjs --write\`.`,
    );
  }
  console.log(`client bundle baseline matches ${baselineFile}`);
} else if (mode === "--print") {
  process.stdout.write(serialized);
} else {
  throw new Error("Usage: client-bundle-baseline.mjs [--print|--check|--write]");
}
