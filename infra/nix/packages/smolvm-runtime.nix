{
  lib,
  stdenv,
  fetchurl,
  smolvm,
  makeWrapper,
  patchelf,
  gcc-unwrapped,
  bzip2,
  crun,
  jq,
  e2fsprogs,
  util-linux,
  gzip,
  gnutar,
  coreutils,
}:
let
  version = smolvm.version;
  releases = {
    x86_64-linux = {
      asset = "smolvm-${version}-linux-x86_64.tar.gz";
      root = "smolvm-${version}-linux-x86_64";
      hash = smolvm.releaseHashes.x86_64-linux;
    };
    aarch64-linux = {
      asset = "smolvm-${version}-linux-arm64.tar.gz";
      root = "smolvm-${version}-linux-arm64";
      hash = smolvm.releaseHashes.aarch64-linux;
    };
  };
  release =
    releases.${stdenv.hostPlatform.system}
      or (throw "SmolVM ${version} has no Linux runtime for ${stdenv.hostPlatform.system}");
  linuxRpath = lib.makeLibraryPath [
    gcc-unwrapped.lib
    bzip2
  ];
  runtimeTools = [
    crun
    jq
    e2fsprogs
    util-linux
    gzip
    gnutar
    coreutils
  ];
in
stdenv.mkDerivation {
  pname = "ainigma-smolvm-runtime";
  inherit version;

  src = fetchurl {
    url = "https://github.com/smol-machines/smolvm/releases/download/v${version}/${release.asset}";
    inherit (release) hash;
  };
  sourceRoot = release.root;

  nativeBuildInputs = [
    makeWrapper
    patchelf
  ];
  dontPatchELF = true;
  dontPatchShebangs = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/libexec/smolvm" "$out/bin"
    cp -R . "$out/libexec/smolvm/"
    chmod +x "$out/libexec/smolvm/smolvm" "$out/libexec/smolvm/smolvm-bin"
    patchShebangs "$out/libexec/smolvm/smolvm"

    # The guest rootfs contains no deployment secrets. The worker's dedicated
    # service UID must be able to traverse and read the release-owned files.
    chmod -R a+rX "$out/libexec/smolvm/agent-rootfs"

    patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} \
      --set-rpath '$ORIGIN/lib:${linuxRpath}' \
      "$out/libexec/smolvm/smolvm-bin"
    for library in "$out"/libexec/smolvm/lib/*.so*; do
      if patchelf --print-needed "$library" >/dev/null 2>&1; then
        patchelf --set-rpath '$ORIGIN:${linuxRpath}' "$library"
      fi
    done

    makeWrapper "$out/libexec/smolvm/smolvm" "$out/bin/smolvm" \
      --set-default SMOLVM_AGENT_ROOTFS "$out/libexec/smolvm/agent-rootfs" \
      --prefix PATH : ${lib.makeBinPath runtimeTools}

    runHook postInstall
  '';

  meta = {
    description = "Pinned SmolVM runtime used by the Ainigma sandbox worker";
    homepage = "https://github.com/smol-machines/smolvm";
    license = lib.licenses.asl20;
    platforms = builtins.attrNames releases;
    mainProgram = "smolvm";
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
