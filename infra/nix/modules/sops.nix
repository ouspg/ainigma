{ ... }:
{
  # Decrypt the committed Supabase .env using the host's own SSH ed25519 key.
  # sops-nix converts the SSH key to an age identity at runtime; nothing is
  # copied elsewhere. The file should also be encrypted to the operator
  # recovery recipient in infra/.sops.yaml, so replacing the VM does not
  # destroy access to the configuration.
  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  # Install the decrypted environment into /run so it is never persisted on
  # either the root disk or the Cinder data volume.
  sops.useSystemdActivation = true;

  sops.defaultSopsFile = ../supabase.env;

  sops.secrets.supabase-env = {
    format = "dotenv";
    path = "/run/secrets/supabase.env";
    owner = "root";
    group = "root";
    mode = "0600";
    restartUnits = [ "supabase.service" ];
  };

}
