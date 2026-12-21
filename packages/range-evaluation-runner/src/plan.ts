import type { z } from "zod";
import { chatgpt as provider } from "./chatgpt.ts";

/** Use the verified operator's ChatGPT plan for one independent prompt per call. */
export function chatgpt(model: string, accessToken: string, schema?: z.ZodType) {
  return provider({ model }, { kind: "operator", access_token: accessToken }, schema);
}
