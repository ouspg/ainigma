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
      runtimeInputs = [pkgs.sops];
      text = ''
        if [ -n "''${SOPS_SECRETS_FILE:-}" ]; then
          # SOPS invokes /bin/sh. Quote each argument for the Bash
          # supplied by binSh, then replace the shell with the worker.
          printf -v command '%q ' ${worker}/bin/${name} "$@"
          sops_args=(exec-env --same-process)
          if [ -n "''${SOPS_EXEC_USER:-}" ]; then
            sops_args+=(--user "$SOPS_EXEC_USER")
          fi
          exec sops "''${sops_args[@]}" "$SOPS_SECRETS_FILE" "exec $command"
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
