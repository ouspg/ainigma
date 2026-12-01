{ ... }:
{
  # Temporary shared-VM teaching profile: direct Rust workers with one
  # rootless, user-namespaced Podman container per participant instance.
  ainigma.challengeWorkers = {
    runtime = "podman";
    guestPort = 1337;
    # The shellcode assignment intentionally contains a setuid transition.
    # This profile omits only no-new-privileges inside the container.
    isolationProfile = "setuid-exercise";
    maxSandboxes = 4;
    sandboxCpus = 1;
    sandboxMemoryMiB = 512;
    sandboxStorageGiB = 2;
    sandboxOverlayGiB = 2;
    totalSandboxCpus = 4;
    totalSandboxMemoryMiB = 2048;
    totalSandboxStorageGiB = 16;
    portRangeStart = 40000;
    portRangeSize = 4;

    # The first full-host test may use a digest-checked docker-save archive.
    # Digest-pinned OCI references are also supported directly by Podman.
    localTarArtifacts = true;
  };
}
