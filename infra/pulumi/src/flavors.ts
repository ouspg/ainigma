const capacities = {
  "standard.tiny": { cores: 1, memoryGiB: 0.9 },
  "standard.small": { cores: 2, memoryGiB: 1.9 },
  "standard.medium": { cores: 3, memoryGiB: 3.9 },
  "standard.large": { cores: 4, memoryGiB: 7.8 },
  "standard.xlarge": { cores: 6, memoryGiB: 15 },
  "standard.xxlarge": { cores: 8, memoryGiB: 31 },
  "standard.3xlarge": { cores: 8, memoryGiB: 62 },
  "io.70GB": { cores: 2, memoryGiB: 9.7 },
  "io.160GB": { cores: 4, memoryGiB: 19 },
  "io.340GB": { cores: 8, memoryGiB: 39 },
  "io.700GB": { cores: 16, memoryGiB: 78 },
  "io.2.80GB": { cores: 2, memoryGiB: 12.7 },
  "io.2.240GB": { cores: 4, memoryGiB: 26 },
  "io.2.550GB": { cores: 8, memoryGiB: 54 },
  "io.2.1200GB": { cores: 16, memoryGiB: 107 },
} as const;

export type Flavor = keyof typeof capacities;
export type HostFlavors = Record<"front" | "worker" | "supabase", Flavor>;

function isFlavor(value: string): value is Flavor {
  return Object.hasOwn(capacities, value);
}

export function configuredFlavor(value: string): Flavor {
  if (!isFlavor(value))
    throw new Error(
      `Cannot verify the CSC quota for flavor ${value}; add its capacity first`,
    );
  return value;
}

export function validateVmBudget(flavors: HostFlavors) {
  let cores = 0;
  let memoryGiB = 0;
  for (const flavor of Object.values(flavors)) {
    const capacity = capacities[flavor];
    cores += capacity.cores;
    memoryGiB += capacity.memoryGiB;
  }
  if (cores > 8 || memoryGiB > 32)
    throw new Error(
      `Configured VMs require ${cores} vCPUs and approximately ${memoryGiB} GiB; the default CSC quota is 8 vCPUs and 32 GiB`,
    );
  return { cores, memoryGiB, quotaCores: 8, quotaMemoryGiB: 32 };
}
