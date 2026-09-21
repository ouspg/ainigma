import { z } from "astro/zod";
import type { Database } from "@ainigma/supabase-types/public";

type PublicRpc = Database["public"]["Functions"];
type NonEmptyStringTuple<Value extends string> = readonly [Value, ...Value[]];

export type PublicRpcRow<Name extends keyof PublicRpc> =
  PublicRpc[Name]["Returns"] extends readonly (infer Row)[] ? Row : never;

/** Define every value in a generated string union exactly once for runtime validation. */
export function exhaustiveStringEnumSchema<Value extends string>() {
  return <const Values extends NonEmptyStringTuple<Value>>(
    values: Values & ([Value] extends [Values[number]] ? unknown : never),
  ) => z.enum(values);
}
