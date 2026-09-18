import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import * as pulumi from "@pulumi/pulumi";
import {
  createNixosImage,
  hashImage,
  validateImageDigests,
} from "../src/image.ts";

void pulumi.runtime.setMocks({
  newResource: ({ id, inputs, name }) => ({
    id: id ?? `${name}-id`,
    state: {
      ...inputs,
      checksum: inputs["properties"]?.["ainigma_md5"],
      sizeBytes: 123,
    },
  }),
  call: ({ inputs }) => inputs,
});

void test("configured image digests are strict and do not read an image", () => {
  const sha256 = "a".repeat(64);
  const md5 = "b".repeat(32);
  assert.deepEqual(validateImageDigests(sha256, md5), { md5, sha256 });
  for (const invalid of ["", "A".repeat(64), "a".repeat(63), "g".repeat(64)])
    assert.throws(() => validateImageDigests(invalid, md5), /SHA-256/);
  assert.throws(() => validateImageDigests(sha256, "b".repeat(31)), /MD5/);
});

void test("explicit image hashing returns upload checksums", async (t) => {
  const directory = mkdtempSync(join(tmpdir(), "ainigma-image-test-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const image = join(directory, "image.qcow2");
  writeFileSync(image, "ainigma\n");
  assert.deepEqual(await hashImage(image), {
    md5: "ea2382977b5df664b545f4cd07eb8c11",
    sha256: "bb78cecdb4c7644cb0e79b9c5e5e965893bf87e7d2da83259284cf3a309d4aac",
  });
});

void test("normal image declaration does not read the local path", async () => {
  const path = "/definitely/missing/ainigma.qcow2";
  const digests = validateImageDigests("a".repeat(64), "b".repeat(32));
  const declared = createNixosImage(path, digests);
  assert.equal(await outputValue(declared.image.localFilePath), path);
  assert.equal(await outputValue(declared.glanceChecksum), digests.md5);
  assert.equal(await outputValue(declared.sizeBytes), 123);
});

function outputValue<T>(output: pulumi.Output<T>): Promise<T> {
  return new Promise((resolve) => {
    output.apply((value) => {
      resolve(value);
      return value;
    });
  });
}
