{ ... }:
{
  # Temporary shared-VM teaching profile: direct Rust workers with one
  # rootless, user-namespaced Podman container per learner instance.
  ainigma.challengeWorkers = {
    runtime = "podman";
    # The shellcode assignment intentionally contains a setuid transition.
    # This profile omits only no-new-privileges inside the container.
    isolationProfile = "setuid-exercise";
    maxSandboxes = 2;
    sandboxCpus = 1;
    sandboxMemoryMiB = 512;
    sandboxStorageGiB = 2;
    sandboxOverlayGiB = 2;
    totalSandboxCpus = 2;
    totalSandboxMemoryMiB = 1024;
    totalSandboxStorageGiB = 8;
    portRangeStart = 40000;
    portRangeSize = 2;

    # The first full-host test may use a digest-checked docker-save archive.
    # Digest-pinned OCI references are also supported directly by Podman.
    localTarArtifacts = true;
  };
}
