{
  mkWorker,
  pkgs,
  smolvm,
}:
assert pkgs.stdenv.hostPlatform.isLinux;
let
  runtime = pkgs.callPackage ./smolvm-runtime.nix { inherit smolvm; };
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
  nativeBuildInputs = [ pkgs.makeWrapper ];
  postInstall = ''
    wrapProgram $out/bin/ainigma-sandbox-worker \
      --set-default SMOLVM_LIB_DIR ${runtime}/libexec/smolvm/lib \
      --set-default SMOLVM_AGENT_ROOTFS ${runtime}/libexec/smolvm/agent-rootfs \
      --prefix PATH : ${pkgs.lib.makeBinPath runtimeTools}
  '';
}
