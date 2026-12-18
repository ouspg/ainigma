#!/usr/bin/env bash
# Exercise the exact Git -> bare mirror -> Nix derivation -> build boundary.
# Run from the repository root with nix develop .#range -c bash infra/nix/tests/range-build.sh
set -euo pipefail
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
git init -q --initial-branch=range-release "$fixture/release"
shell=$(dirname "$(dirname "$(readlink -f "$(command -v bash)")")")
cat > "$fixture/release/flake.nix" <<NIX
{
  outputs = { self }:
    let package = name: builtins.derivation {
      inherit name;
      system = "x86_64-linux";
      builder = builtins.appendContext "$shell/bin/bash" { "$shell".path = true; };
      args = [ "-c" "echo fixture > \$out" ];
    };
    in {
      nixosConfigurations.ainigma-range.config.system.build.toplevel = package "nixos-system-ainigma-range-fixture";
      packages.x86_64-linux.range-build-inputs = package "range-build-inputs";
    };
}
NIX
git -C "$fixture/release" add flake.nix
git -C "$fixture/release" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
PYTHONPATH=infra/nix/scripts python3 - "$fixture" <<'PY'
from pathlib import Path
import sys
import range_release as controller

root = Path(sys.argv[1])
controller.SOURCE = root / "source.git"
controller.REMOTE = str(root / "release")
controller.token = lambda: "fixture"
sha = controller.run("git", "-C", controller.REMOTE, "rev-parse", "HEAD")
controller.fetch(sha)
paths = controller.evaluate(sha)
for _ in range(2):
    controller.run("nix", "build", "--out-link", root / "candidate", "--no-write-lock-file",
                   *(drv + "^out" for drv, _ in paths.values()))
    controller.run("nix-store", "--check-validity", *(out for _, out in paths.values()))
    assert all(Path(out).read_text() == "fixture\n" for _, out in paths.values())
print("Release mirror, immutable Nix build and repeat build passed")
PY
