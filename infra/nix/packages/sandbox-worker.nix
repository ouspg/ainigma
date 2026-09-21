{
  mkWorker,
  pkgs,
}:
assert pkgs.stdenv.hostPlatform.isLinux; let
  runtimeTools = [
    pkgs.coreutils
    pkgs.crun
    pkgs.e2fsprogs
    pkgs.gzip
    pkgs.gnutar
    pkgs.jq
    pkgs.podman
    pkgs.util-linux
  ];
in
  mkWorker "ainigma-sandbox-worker" {
    nativeBuildInputs = [pkgs.makeWrapper];
    postInstall = ''
      wrapProgram $out/bin/ainigma-sandbox-worker \
        --prefix PATH : ${pkgs.lib.makeBinPath runtimeTools}
    '';
  }
