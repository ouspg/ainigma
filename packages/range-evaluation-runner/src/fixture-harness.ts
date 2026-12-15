import { serve } from "./harness.ts";
import { policy } from "./fixture-policy.ts";

await serve(policy);
