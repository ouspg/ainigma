import { describe, expect, it } from "vite-plus/test";
import { readBoundedForm, readBoundedJson } from "./request-body";

function request(body: BodyInit, headers?: HeadersInit, signal?: AbortSignal) {
  return new Request("https://ainigma.test/auth/start", {
    method: "POST",
    headers,
    body,
    signal,
    duplex: "half",
  } as RequestInit);
}

describe("bounded request bodies", () => {
  it("counts UTF-8 bytes and accepts the exact JSON byte limit", async () => {
    const body = JSON.stringify({ value: "ä" });
    const bytes = new TextEncoder().encode(body).byteLength;
    await expect(readBoundedJson(request(body), bytes)).resolves.toEqual({ data: { value: "ä" } });
    expect(await readBoundedJson(request(body), bytes - 1)).toHaveProperty("response.status", 413);
  });

  it("rejects malformed and excessive declared lengths before consuming the body", async () => {
    for (const [length, status] of [
      ["-1", 400],
      ["1.5", 400],
      ["100", 413],
    ] as const) {
      const value = request("{}", { "Content-Length": length });
      expect(await readBoundedJson(value, 2)).toHaveProperty("response.status", status);
      expect(value.bodyUsed).toBe(false);
    }
  });

  it("cancels a chunked body that exceeds its claimed length", async () => {
    let cancelled = false;
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode("{}"));
        controller.enqueue(new TextEncoder().encode("extra"));
      },
      cancel() {
        cancelled = true;
      },
    });
    const result = await readBoundedJson(request(body, { "Content-Length": "2" }), 2);
    expect(result).toHaveProperty("response.status", 413);
    expect(cancelled).toBe(true);
  });

  it("cancels a stalled body when the request is aborted", async () => {
    let cancelled = false;
    const controller = new AbortController();
    const body = new ReadableStream<Uint8Array>({
      cancel() {
        cancelled = true;
      },
    });
    const pending = readBoundedJson(request(body, undefined, controller.signal), 64);
    controller.abort();
    expect(await pending).toHaveProperty("response.status", 408);
    expect(cancelled).toBe(true);
  });

  it("rejects invalid JSON encodings and malformed multipart forms", async () => {
    expect(await readBoundedJson(request(new Uint8Array([0xff])), 64)).toHaveProperty(
      "response.status",
      400,
    );
    expect(await readBoundedJson(request("{"), 64)).toHaveProperty("response.status", 400);
    expect(
      await readBoundedForm(request("invalid", { "Content-Type": "multipart/form-data" })),
    ).toHaveProperty("response.status", 400);
  });

  it("parses both supported form encodings", async () => {
    const multipart = new FormData();
    multipart.set("locale", "fi");
    for (const body of [new URLSearchParams({ locale: "fi" }), multipart]) {
      const result = await readBoundedForm(request(body));
      expect("data" in result && result.data.get("locale")).toBe("fi");
    }
  });

  it("enforces the form byte limit without Content-Length", async () => {
    const result = await readBoundedForm(
      request(new URLSearchParams({ next: "a".repeat(65_536) })),
    );
    expect(result).toHaveProperty("response.status", 413);
  });
});
