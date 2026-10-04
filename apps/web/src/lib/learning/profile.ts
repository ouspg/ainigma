import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import type { PublicRpcRow } from "../supabase/rpc-contract";
import { throwRpcError } from "../supabase/rpc";
import type { StudentProfile } from "./types";

const profileRowSchema = z.object({
  display_name: z.string().trim().min(1),
}) satisfies z.ZodType<Pick<PublicRpcRow<"get_my_profile">, "display_name">>;

export async function loadStudentProfile(
  supabase: SupabaseClient<Database>,
): Promise<StudentProfile> {
  const { data, error } = await supabase.rpc("get_my_profile");
  if (error) throwRpcError("Unable to load the authenticated profile.", error);
  const displayName = profileRowSchema.parse(data[0]).display_name;

  return {
    displayName,
    firstName: displayName.split(/\s+/)[0] ?? displayName,
  };
}
