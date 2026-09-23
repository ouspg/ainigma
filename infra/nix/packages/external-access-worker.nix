{
  mkLayeredImage,
  mkWorker,
  pkgs,
}:
assert pkgs.stdenv.hostPlatform.isLinux; let
  name = "ainigma-external-access-worker";
  worker = mkWorker name {
    nativeCheckInputs = [pkgs.cacert];
    preCheck = ''
      export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
    '';
  };
  entrypointFor = worker:
    pkgs.writeShellApplication {
      name = "${name}-entrypoint";
      runtimeInputs = [
        pkgs.sops
        pkgs.util-linux
      ];
      text = ''
        if [ -n "''${SOPS_SECRETS_FILE:-}" ]; then
          if [ -n "''${SOPS_EXEC_USER:-}" ]; then
            # SOPS provides the decrypted environment to this command. Drop
            # credentials only after decryption, and enable NNP for the worker.
            printf -v command '%q ' \
              ${pkgs.util-linux}/bin/setpriv \
              "--reuid=$SOPS_EXEC_USER" \
              "--regid=$SOPS_EXEC_USER" \
              --init-groups \
              --no-new-privs \
              -- \
              ${worker}/bin/${name} "$@"
          else
            printf -v command '%q ' ${worker}/bin/${name} "$@"
          fi
          exec sops exec-env --same-process "$SOPS_SECRETS_FILE" "exec $command"
        fi
        exec ${worker}/bin/${name} "$@"
      '';
    };
  entrypoint = entrypointFor worker;
  # The entrypoint's closure includes the worker and SOPS. SOPS exec-env also
  # requires an actual /bin/sh in the rootfs.
  imageContents = [
    entrypoint
    pkgs.dockerTools.binSh
    pkgs.cacert
  ];
  imageConfig = {
    Entrypoint = ["${entrypoint}/bin/${name}-entrypoint"];
    Cmd = [
      "poll"
      "--watch"
      "--interval-seconds"
      "30"
    ];
    Env = ["SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
    User = "10001:10001";
  };
  mkImage = builder:
    mkLayeredImage {
      inherit builder name;
      contents = imageContents;
      config = imageConfig;
    };
  image = mkImage pkgs.dockerTools.buildLayeredImage;
  streamImage = mkImage pkgs.dockerTools.streamLayeredImage;
in {
  package = worker;
  inherit
    entrypoint
    entrypointFor
    image
    streamImage
    ;
}
