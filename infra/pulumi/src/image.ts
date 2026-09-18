import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";

import * as openstack from "@pulumi/openstack";
import { isMd5Digest, isSha256Digest } from "./validation.ts";

export interface ImageDigests {
  readonly md5: string;
  readonly sha256: string;
}

export function validateImageDigests(
  sha256: string,
  md5: string,
): ImageDigests {
  if (!isSha256Digest(sha256))
    throw new Error("baseImageSha256 must be a lowercase SHA-256 digest");
  if (!isMd5Digest(md5))
    throw new Error("baseImageMd5 must be a lowercase MD5 digest");
  return { md5, sha256 };
}

export function createNixosImage(imagePath: string, digests: ImageDigests) {
  const name = `ainigma-nixos-csc-pouta-${digests.sha256.slice(0, 12)}`;

  const image = new openstack.images.Image(
    "ainigma-nixos-csc-pouta",
    {
      name,
      containerFormat: "bare",
      diskFormat: "qcow2",
      localFilePath: imagePath,
      visibility: "private",
      verifyChecksum: true,
      properties: {
        ainigma_sha256: digests.sha256,
        ainigma_md5: digests.md5,
      },
      tags: ["ainigma", "nixos"],
    },
    {
      deleteBeforeReplace: false,
      replaceOnChanges: ["name"],
      customTimeouts: { create: "60m" },
    },
  );

  return {
    image,
    sha256: digests.sha256,
    sizeBytes: image.sizeBytes,
    glanceChecksum: image.checksum,
  };
}

export async function hashImage(filePath: string): Promise<ImageDigests> {
  const md5 = createHash("md5");
  const sha256 = createHash("sha256");

  const chunks: AsyncIterable<Buffer> = createReadStream(filePath);
  for await (const chunk of chunks) {
    md5.update(chunk);
    sha256.update(chunk);
  }

  return {
    md5: md5.digest("hex"),
    sha256: sha256.digest("hex"),
  };
}
