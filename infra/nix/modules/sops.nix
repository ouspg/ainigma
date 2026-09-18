{ ... }:
{
  # Decrypt each host's committed secrets using its own SSH ed25519 key.
  # sops-nix converts the SSH key to an age identity at runtime; nothing is
  # copied elsewhere. Secret declarations and source files remain host-local.
  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  # Install decrypted values into /run rather than persistent storage.
  sops.useSystemdActivation = true;
}
