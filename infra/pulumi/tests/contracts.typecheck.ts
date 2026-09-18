import type { DeploymentInventoryInputs } from "../src/deployment.ts";
import type { DatabaseTransport, WorkerProfile } from "../src/worker-logins.ts";
import type { Flavor } from "../src/flavors.ts";

// Each invalid example changes only one invariant; tsc must reject each one.
export function checkContracts(inventory: DeploymentInventoryInputs) {
  const accept = (value: DeploymentInventoryInputs) => value;
  // @ts-expect-error Version is derived, not configurable.
  accept({ ...inventory, schemaVersion: 2 });
  // @ts-expect-error Environment is derived from stack, not independently configurable.
  accept({ ...inventory, environment: "production" });
  // @ts-expect-error Stack names must be reviewed.
  accept({ ...inventory, stack: "prodution" });
  const { frontPublicIpv4, ...withoutFront } = inventory;
  const { dataPrivateIpv4, ...withoutData } = inventory;
  const { workerPrivateIpv4, ...withoutWorker } = inventory;
  // @ts-expect-error Front address is required.
  accept(withoutFront);
  // @ts-expect-error Data address is required.
  accept(withoutData);
  // @ts-expect-error Worker address is required.
  accept(withoutWorker);
  const transport = (value: DatabaseTransport) => value;
  transport({ host: "127.0.0.1", sslmode: "disable" });
  transport({ host: "db.internal", sslmode: "verify-full" });
  // @ts-expect-error Plaintext is not valid for a remote host.
  transport({ host: "db.internal", sslmode: "disable" });
  // @ts-expect-error Certificates do not apply to plaintext.
  transport({ host: "localhost", sslmode: "disable", sslrootcert: "/ca.pem" });
  // @ts-expect-error TLS without identity verification is not permitted.
  transport({ host: "db.internal", sslmode: "require" });
  // @ts-expect-error Profiles must come from the reviewed capability map.
  const profile: WorkerProfile = "arbitrary";
  // @ts-expect-error Flavors must have a known capacity.
  const flavor: Flavor = "arbitrary";
  return {
    profile,
    flavor,
    frontPublicIpv4,
    dataPrivateIpv4,
    workerPrivateIpv4,
  };
}
