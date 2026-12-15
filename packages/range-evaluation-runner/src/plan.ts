import type { z } from "zod";
import { accessToken } from "./chatgpt-profile.ts";
import { chatgpt as provider } from "./chatgpt.ts";

/** Use this installation's authorized ChatGPT plan for one independent prompt per call. */
export function chatgpt(model: string, schema?: z.ZodType) {
  return provider({ model }, schema, accessToken);
}
