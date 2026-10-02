import { z } from "astro/zod";
import type { Database } from "@ainigma/supabase-types/public";

type PublicRpc = Database["public"]["Functions"];
type NonEmptyStringTuple<Value extends string> = readonly [Value, ...Value[]];

type RpcResultRow<Name extends keyof PublicRpc> =
  PublicRpc[Name]["Returns"] extends readonly (infer Row)[] ? Row : never;

/** Generated table-return RPC types omit SQL nullability; declare nullable columns explicitly. */
export type PublicRpcRow<
  Name extends keyof PublicRpc,
  NullableColumns extends keyof RpcResultRow<Name> = never,
> = Omit<RpcResultRow<Name>, NullableColumns> & {
  [Key in NullableColumns]: RpcResultRow<Name>[Key] | null;
};

/** Cover every value in a generated string union for runtime validation. */
export function exhaustiveStringEnumSchema<Value extends string>() {
  return <const Values extends NonEmptyStringTuple<Value>>(
    values: Values & ([Value] extends [Values[number]] ? unknown : never),
  ) => z.enum(values);
}
