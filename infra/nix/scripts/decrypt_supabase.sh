#!/usr/bin/env bash
set -euo pipefail

# Explicit operator command: plaintext is printed to stdout. Never use in a Nix build.
env_name="${1:?usage: $(basename "$0") <staging|production>}"
case "$env_name" in
  staging)
    sops_config_name=".sops.yaml"
    ;;
  production|prod)
    env_name="production"
    sops_config_name=".sops.production.yaml"
    ;;
  *)
    echo "Deployment must be staging or production" >&2
    exit 2
    ;;
esac
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
infra_dir="$(cd -- "$script_dir/../.." && pwd)"
export SOPS_CONFIG="${SOPS_CONFIG:-$infra_dir/$sops_config_name}"
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/ainigma/$env_name/ainigma-recover.txt}"
exec sops decrypt "$script_dir/../supabase.$env_name.env"
