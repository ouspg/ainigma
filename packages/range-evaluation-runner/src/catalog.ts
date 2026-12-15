import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { chmod, mkdtemp, rm } from "node:fs/promises";
import { createServer as http, type IncomingMessage, type ServerResponse } from "node:http";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import type { components } from "@ainigma/range-client";
import { begin, clientIdSchema, InvalidCodexAuth } from "./chatgpt-oauth.ts";
import {
  authorize,
  disconnect,
  importCodex,
  installation,
  savePrivate,
} from "./chatgpt-profile.ts";
import { createChat } from "./operator-chat.ts";
import { discover } from "./providers.ts";

type Catalog = components["schemas"]["Catalog"];
const random = () => randomBytes(32).toString("hex");
const home = "http://localhost:55410/#catalog";

function resultPage(res: ServerResponse, title: string, detail: string) {
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.end(
    `<!doctype html><html lang="en"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="dark"><title>Ainigma Range</title><main><h1>${title}</h1><p>${detail}</p><p><a href="${home}">Return to Models &amp; harnesses</a></p><p><a href="https://chatgpt.com/settings/usage">Manage usage</a></p></main></html>`,
  );
}

type Pending = {
  expires: number;
  ticket: string;
  clientId: string | undefined;
  auth: ReturnType<typeof begin>;
  cookie?: string;
};

// Runs on the owner's machine. The API can manage the connection or request
// one approved operator intent. Credentials stay on this side of the socket.
export async function openCatalog(state: string) {
  const dir = await mkdtemp(join(state, "host-"));
  const file = join(dir, "catalog.json");
  const path = join(dir, "api.sock");
  let pending: Pending | undefined;
  let busy = false;
  let origin: string;
  const chat = createChat();
  let published: Catalog | undefined;
  const refresh = async (signal: AbortSignal) => {
    published = undefined;
    const value = await discover(signal);
    await savePrivate(file, value);
    published = value;
  };

  async function browser(req: IncomingMessage, res: ServerResponse) {
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("Cache-Control", "no-store");
    res.setHeader(
      "Content-Security-Policy",
      "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
    );
    const current = pending;
    if (
      req.method !== "GET" ||
      "http://" + req.headers.host !== origin ||
      !req.url?.startsWith("/") ||
      !current ||
      current.expires < Date.now()
    ) {
      res.writeHead(404).end();
      return;
    }
    const cookieName = "ainigma_" + current.auth.state.slice(0, 16);
    if (!current.cookie && req.url === "/connect/" + current.ticket) {
      current.cookie = random();
      res
        .writeHead(303, {
          "Set-Cookie":
            cookieName +
            "=" +
            current.cookie +
            "; Path=/auth/callback; HttpOnly; SameSite=Lax; Max-Age=600",
          location: current.auth.url,
        })
        .end();
      return;
    }
    const params = new URL(req.url, origin).searchParams;
    if (
      !req.url.startsWith("/auth/callback?") ||
      !current.cookie ||
      !req.headers.cookie?.split(/;\s*/).includes(cookieName + "=" + current.cookie) ||
      params.getAll("state").length !== 1 ||
      params.get("state") !== current.auth.state ||
      busy
    ) {
      res.writeHead(400).end();
      return;
    }
    pending = undefined;
    busy = true;
    chat.cancel();
    res.setHeader(
      "Set-Cookie",
      cookieName + "=; Path=/auth/callback; HttpOnly; SameSite=Lax; Max-Age=0",
    );
    try {
      const code = params.get("code");
      const client = params.get("client_id") ?? current.clientId;
      if (
        params.has("error") ||
        !code ||
        code.length > 4096 ||
        params.getAll("code").length !== 1 ||
        params.getAll("client_id").length > 1 ||
        !clientIdSchema.safeParse(client).success ||
        (current.clientId && current.clientId !== client)
      )
        throw new Error("Invalid callback");
      const result = await authorize(
        client!,
        origin + "/auth/callback",
        code,
        current.auth,
        AbortSignal.timeout(20000),
      );
      await refresh(AbortSignal.timeout(11000));
      if (result === "disabled")
        resultPage(
          res,
          "ChatGPT plan access is off",
          "To use models here, return to the catalog and enable ChatGPT plan access.",
        );
      else if (result === "welcome")
        resultPage(
          res,
          "ChatGPT connected",
          "Operator chat with a ChatGPT model and eligible evaluations use your ChatGPT plan or credits. You can manage usage and disconnect in ChatGPT settings.",
        );
      else res.writeHead(303, { location: home }).end();
    } catch {
      resultPage(
        res,
        "ChatGPT connection not confirmed",
        "Return to the catalog to check the connection and try again.",
      );
    } finally {
      busy = false;
    }
  }

  const callback = http(
    { headersTimeout: 5000, requestTimeout: 10000, maxHeaderSize: 16384 },
    (req, res) => {
      void browser(req, res).catch(() => res.destroy());
    },
  );
  callback.maxConnections = 8;
  callback.maxRequestsPerSocket = 1;
  callback.setTimeout(35000);

  async function command(line: string, parent: AbortSignal) {
    if (busy) throw new Error("Catalog busy");
    const importing = line.startsWith("import ");
    if (line !== "connect\n" && line !== "refresh\n" && line !== "disconnect\n" && !importing)
      return chat.reply(line, published, parent);
    // Management always takes priority. Discard any late reply from the old grant.
    chat.cancel();
    busy = true;
    const signal = AbortSignal.timeout(11000);
    try {
      if (importing) {
        const raw = line.slice("import ".length).replace(/\n$/, "");
        try {
          await importCodex(raw, signal);
        } catch (error) {
          if (error instanceof InvalidCodexAuth) return "invalid";
          throw error;
        }
        await refresh(signal);
        return "ok";
      }
      switch (line) {
        case "connect\n": {
          const { hostId, clientId, consentRequired } = await installation();
          const auth = begin(hostId, origin + "/auth/callback", clientId, consentRequired);
          pending = { ticket: random(), expires: Date.now() + 600000, clientId, auth };
          return origin + "/connect/" + pending.ticket;
        }
        case "refresh\n":
          await refresh(signal);
          return "ok";
        case "disconnect\n": {
          pending = undefined;
          const confirmed = await disconnect(signal);
          await refresh(signal);
          return confirmed ? "ok" : "unconfirmed";
        }
        default:
          throw new Error("Invalid catalog command");
      }
    } finally {
      busy = false;
    }
  }

  const sockets = new Set<Socket>();
  const control = createServer((socket) => {
    sockets.add(socket);
    const peer = new AbortController();
    const deadline = setTimeout(() => socket.destroy(), 12_500);
    socket.once("close", () => {
      clearTimeout(deadline);
      sockets.delete(socket);
      peer.abort();
    });
    socket.once("end", () => peer.abort());
    socket.on("error", () => socket.destroy());
    let line = "";
    socket.on("data", (chunk: Buffer) => {
      if (socket.writableEnded) return;
      if (line.includes("\n") || line.length + chunk.length > 17 * 1024) {
        peer.abort();
        socket.end("error\n");
        return;
      }
      // Canonical requests contain ASCII only. Preserve every byte for comparison.
      line += chunk.toString("latin1");
      if (!line.includes("\n")) return;
      void command(line, peer.signal)
        .catch(() => "error")
        .then((result) => {
          if (!peer.signal.aborted) socket.end(result + "\n");
        });
    });
  });
  control.maxConnections = 4;

  async function close() {
    pending = undefined;
    chat.cancel();
    for (const socket of sockets) socket.destroy();
    callback.closeAllConnections();
    for (const server of [callback, control])
      if (server.listening) await new Promise<void>((resolve) => server.close(() => resolve()));
    await rm(dir, { recursive: true, force: true });
  }
  try {
    await refresh(AbortSignal.timeout(11000));
    callback.listen(0, "127.0.0.1");
    await once(callback, "listening");
    const address = callback.address();
    if (!address || typeof address === "string") throw new Error("Missing browser port");
    origin = "http://127.0.0.1:" + address.port;
    control.listen(path);
    await once(control, "listening");
    await chmod(path, 0o600);
    return { file, path, close };
  } catch {
    await close();
    throw new Error("Catalog startup failed");
  }
}
