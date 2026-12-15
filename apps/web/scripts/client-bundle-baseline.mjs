import { createHash } from "node:crypto";
import { existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { gzipSync } from "node:zlib";

const webRoot = fileURLToPath(new URL("../", import.meta.url));
const dist = process.env.AINIGMA_DEV_DIST ?? join(webRoot, "dist");
const clientDirectory = join(dist, "client/_astro");
const serverDirectory = join(dist, "server");
const budgetFile = join(webRoot, "baselines/client-bundles.json");

const componentEntries = {
  ActivityCenter: "/src/components/islands/ActivityCenter.tsx",
  TaskPageStatusIsland: "/src/components/islands/TaskPageStatusIsland.tsx",
  TaskWorkspaceIsland: "/src/components/islands/TaskWorkspaceIsland.tsx",
  DashboardTasks: "/src/components/islands/DashboardTasks.tsx",
  LearningNavigation: "/src/components/shell/LearningNavigation.tsx",
  MobileNavToggle: "/src/components/shell/MobileNavToggle.tsx",
};

// This measures external hydrated module graphs, not native inline scripts in
// rendered HTML. Authenticated SSR output needs a live session, so these route
// variants state their client islands explicitly. `initialEntries` hydrate on
// load (client:load); `deferredEntries` hydrate later (client:idle or client:visible).
const profiles = [
  {
    id: "about",
    route: "/about/",
    initialEntries: [],
    deferredEntries: [],
    clientRouter: false,
  },
  {
    id: "anonymousHome",
    route: "/ (anonymous)",
    initialEntries: [],
    deferredEntries: [],
    clientRouter: false,
  },
  {
    id: "authenticatedHome",
    route: "/ (authenticated)",
    initialEntries: [],
    deferredEntries: [],
    clientRouter: false,
  },
  {
    id: "authenticatedDesk",
    route: "/desk/ (authenticated)",
    initialEntries: ["LearningNavigation", "MobileNavToggle"],
    deferredEntries: ["ActivityCenter", "DashboardTasks"],
    clientRouter: true,
  },
  {
    id: "taskPage",
    route: "/courses/test-course-a-test-course-a-local/week-01/packet-traces/ (authenticated)",
    initialEntries: ["LearningNavigation", "MobileNavToggle"],
    deferredEntries: ["ActivityCenter", "TaskPageStatusIsland", "TaskWorkspaceIsland"],
    clientRouter: true,
  },
];

const staticPagesWithoutIslands = [
  "404.html",
  "500.html",
  "about/index.html",
  "privacy/index.html",
];

function fail(message) {
  throw new Error(`${message}\nRun \`vp run build\` from apps/web before checking budgets.`);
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
    const args = source.slice(start + prefix.length, end);
    return [args.replace(/, void 0, import\.meta\.url$/, "")];
  });
  if (manifests.length !== 1) {
    fail(`Expected one serialized Astro build manifest, found ${manifests.length}.`);
  }
  try {
    return JSON.parse(manifests[0]);
  } catch {
    fail("Could not parse the serialized Astro build manifest.");
  }
}

function findEntry(entryModules, suffix) {
  const matches = Object.entries(entryModules).filter(([source]) => source.endsWith(suffix));
  if (matches.length !== 1) {
    fail(`Expected one build entry ending in ${suffix}, found ${matches.length}.`);
  }
  return matches[0][1];
}

function toClientFile(assetPath) {
  const file = join(dist, "client", assetPath);
  if (!existsSync(file)) fail(`Build manifest references missing client asset ${assetPath}.`);
  return file;
}

function componentFiles(manifest, names) {
  return names.map((name) => {
    const source = componentEntries[name];
    if (!source) fail(`Unknown route entrypoint ${name}.`);
    return toClientFile(findEntry(manifest.entryModules, source));
  });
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

function routeGraph(manifest, profile) {
  const hasReact = profile.initialEntries.length > 0 || profile.deferredEntries.length > 0;
  const initialRoots = componentFiles(manifest, profile.initialEntries);
  const deferredRoots = componentFiles(manifest, profile.deferredEntries);

  if (hasReact) {
    const reactClient = toClientFile(findEntry(manifest.entryModules, "@astrojs/react/client.js"));
    (profile.initialEntries.length > 0 ? initialRoots : deferredRoots).push(reactClient);
  }
  if (profile.clientRouter) {
    initialRoots.push(
      toClientFile(
        findEntry(
          manifest.entryModules,
          "astro/components/ClientRouter.astro?astro&type=script&index=0&lang.ts",
        ),
      ),
    );
  }

  const initial = staticClosure(initialRoots);
  const complete = completeGraph(initial);
  for (const file of completeGraph(staticClosure(deferredRoots))) complete.add(file);
  return { initial, deferred: complete.difference(initial) };
}

// A CSP blocks an inline script whose hash it lacks, and the page breaks silently,
// so every inline script on the prerendered pages must be listed by their policy.
function assertInlineScriptsAreAllowed(relativePath, html) {
  const policy = html.match(/<meta http-equiv="content-security-policy" content="([^"]*)"/)?.[1];
  if (!policy) fail(`Static page ${relativePath} has no Content-Security-Policy.`);
  const allowed = new Set(policy.match(/'sha256-[^']+'/g)?.map((source) => source.slice(1, -1)));
  for (const [, body] of html.matchAll(/<script(?![^>]*\ssrc=)[^>]*>([\s\S]*?)<\/script>/g)) {
    const hash = `sha256-${createHash("sha256").update(body).digest("base64")}`;
    if (!allowed.has(hash)) {
      fail(`Static page ${relativePath} has an inline script its CSP does not allow.`);
    }
  }
}

function assertStaticPages() {
  for (const relativePath of staticPagesWithoutIslands) {
    const file = join(dist, "client", relativePath);
    if (!existsSync(file)) fail(`Missing prerendered page ${file}.`);
    const html = readFileSync(file, "utf8");
    if (html.includes("<astro-island")) {
      fail(`Static page ${relativePath} unexpectedly contains a hydrated client island.`);
    }
    if (!html.includes("data-appearance-menu")) {
      fail(`Static page ${relativePath} is missing the server-rendered appearance control.`);
    }
    assertInlineScriptsAreAllowed(relativePath, html);
  }
}

function createReport() {
  if (!existsSync(clientDirectory) || readdirSync(clientDirectory).length === 0) {
    fail(`Missing production client assets in ${clientDirectory}.`);
  }
  assertStaticPages();
  const manifest = readBuildManifest();
  return {
    profiles: Object.fromEntries(
      profiles.map((profile) => {
        const graph = routeGraph(manifest, profile);
        return [
          profile.id,
          {
            route: profile.route,
            initialEntries: profile.initialEntries,
            deferredEntries: profile.deferredEntries,
            initial: sizeReport(graph.initial),
            deferred: sizeReport(graph.deferred),
          },
        ];
      }),
    ),
  };
}

function budgetLimit(bytes) {
  return bytes === 0 ? 0 : Math.ceil((bytes * 1.1 + 512) / 1024) * 1024;
}

function budgetsFrom(report) {
  return {
    schemaVersion: 2,
    generatedBy: "scripts/client-bundle-baseline.mjs",
    profiles: Object.fromEntries(
      Object.entries(report.profiles).map(([id, profile]) => [
        id,
        {
          route: profile.route,
          maxInitialGzipBytes: budgetLimit(profile.initial.gzipBytes),
          maxDeferredGzipBytes: budgetLimit(profile.deferred.gzipBytes),
        },
      ]),
    ),
  };
}

function checkBudgets(report, budgets) {
  if (budgets.schemaVersion !== 2) fail("Client bundle budgets use an unsupported schema.");
  const expectedIds = Object.keys(report.profiles);
  if (JSON.stringify(Object.keys(budgets.profiles)) !== JSON.stringify(expectedIds)) {
    fail("Client bundle budget profiles do not match the measured route profiles.");
  }

  for (const [id, measured] of Object.entries(report.profiles)) {
    const budget = budgets.profiles[id];
    for (const phase of ["Initial", "Deferred"]) {
      const actual = measured[phase.toLowerCase()].gzipBytes;
      const maximum = budget[`max${phase}GzipBytes`];
      if (!Number.isInteger(maximum) || maximum < 0) {
        fail(`Client bundle profile ${id} has an invalid ${phase.toLowerCase()} budget.`);
      }
      if (actual > maximum) {
        fail(
          `${id} ${phase.toLowerCase()} client code is ${actual} gzip bytes; budget is ${maximum}.`,
        );
      }
    }
  }
}

// `--write` only tightens an existing budget. Raising one needs `--allow-growth`, so
// growth is always a visible decision in review. New profiles start at their size.
function ratchetBudgets(report, previous, allowGrowth) {
  const next = budgetsFrom(report);
  if (allowGrowth || !previous) return next;
  for (const [id, budget] of Object.entries(next.profiles)) {
    const prior = previous.profiles?.[id];
    if (!prior) continue;
    for (const phase of ["Initial", "Deferred"]) {
      const key = `max${phase}GzipBytes`;
      const actual = report.profiles[id][phase.toLowerCase()].gzipBytes;
      if (actual > prior[key]) {
        throw new Error(
          `${id} ${phase.toLowerCase()} client code is ${actual} gzip bytes, over its budget of ${prior[key]}. Rerun with --allow-growth if the growth is intended.`,
        );
      }
      budget[key] = Math.min(budget[key], prior[key]);
    }
  }
  return next;
}

const report = createReport();
const [mode = "--print", option] = process.argv.slice(2);

if (mode === "--write" && (option === undefined || option === "--allow-growth")) {
  const previous = existsSync(budgetFile) ? JSON.parse(readFileSync(budgetFile, "utf8")) : null;
  const budgets = ratchetBudgets(report, previous, option === "--allow-growth");
  writeFileSync(budgetFile, `${JSON.stringify(budgets, null, 2)}\n`);
  console.log(`wrote ${budgetFile}`);
} else if (mode === "--check") {
  if (!existsSync(budgetFile)) fail(`Missing ${budgetFile}.`);
  checkBudgets(report, JSON.parse(readFileSync(budgetFile, "utf8")));
  console.log(`client bundle sizes are within ${budgetFile}`);
} else if (mode === "--print") {
  process.stdout.write(`${JSON.stringify(report, null, 2)}\n`);
} else {
  throw new Error("Usage: client-bundle-baseline.mjs [--print|--check|--write [--allow-growth]]");
}
