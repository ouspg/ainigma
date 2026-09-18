#!/usr/bin/env bash
set -euo pipefail

# Explicit operator command: plaintext is printed to stdout. Never use in a Nix build.
env_name="${1:?usage: $(basename "$0") <staging|prod>}"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
export SOPS_CONFIG="${SOPS_CONFIG:-$script_dir/../../.sops.yaml}"
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/$env_name/ainigma-recover.txt}"
exec sops decrypt "$script_dir/../supabase.$env_name.env"
