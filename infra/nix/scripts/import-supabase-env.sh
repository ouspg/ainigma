#!/usr/bin/env nix-shell
#! nix-shell -i bash -p coreutils gawk gnugrep sops ssh-to-age
# shellcheck shell=bash

set -euo pipefail
umask 077

environment="${AINIGMA_DEPLOYMENT:-staging}"
if [[ "${1:-}" == "staging" || "${1:-}" == "production" ]]; then
  environment="$1"
  shift
fi
if [[ "$environment" != "staging" && "$environment" != "production" ]]; then
  echo "Deployment must be staging or production" >&2
  exit 2
fi
case "$environment" in
  staging) ssh_alias="ainigma-staging-data" ;;
  production) ssh_alias="ainigma-prod-data" ;;
esac
host="${1:-$ssh_alias}"
if (( $# > 1 )); then
  echo "Usage: $0 [staging|production] [ssh-alias]" >&2
  exit 2
fi
remote_user="${REMOTE_USER:-cloud-user}"
case "$host" in
  *@*) ssh_target="$host" ;;
  *) ssh_target="$remote_user@$host" ;;
esac

remote_env="/var/lib/ainigma/supabase/.env"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
nix_dir="$(cd -- "$script_dir/.." && pwd)"
infra_dir="$(cd -- "$nix_dir/.." && pwd)"
if [[ "$environment" == "staging" ]]; then
  sops_config="$infra_dir/.sops.yaml"
  data_anchor="ainigma-data"
  recovery_anchor="ainigma-recover"
else
  sops_config="$infra_dir/.sops.production.yaml"
  data_anchor="ainigma-prod-data"
  recovery_anchor="ainigma-prod-recover"
fi
encrypted_env="$nix_dir/supabase.$environment.env"

temporary_directory="$(mktemp -d)"
trap 'rm -rf "$temporary_directory"' EXIT

ssh_public_key="$temporary_directory/ssh_host_ed25519_key.pub"
plain_env="$temporary_directory/supabase.$environment.env.plain"
new_sops_config="$temporary_directory/$(basename -- "$sops_config")"
new_encrypted_env="$temporary_directory/supabase.$environment.env"

echo "Reading the SSH host public key from $ssh_target..."
ssh "$ssh_target" 'cat /etc/ssh/ssh_host_ed25519_key.pub' > "$ssh_public_key"
age_recipient="$(ssh-to-age -i "$ssh_public_key")"

case "$age_recipient" in
  age1*) ;;
  *)
    echo "ssh-to-age returned an invalid recipient: $age_recipient" >&2
    exit 1
    ;;
esac

echo "Using age recipient: $age_recipient"

awk -v recipient="$age_recipient" -v data_anchor="$data_anchor" '
  BEGIN { replaced = 0 }
  $0 ~ ("^[[:space:]]*-[[:space:]]*&" data_anchor "[[:space:]]+age1[[:alnum:]]+[[:space:]]*$") {
    print "  - &" data_anchor " " recipient
    replaced = 1
    next
  }
  { print }
  END {
    if (!replaced) {
      print "Could not find the &" data_anchor " age recipient in the SOPS config" > "/dev/stderr"
      exit 1
    }
  }
' "$sops_config" > "$new_sops_config"

if ! grep -Eq "^[[:space:]]*-[[:space:]]*&${recovery_anchor}[[:space:]]+age1[[:alnum:]]+[[:space:]]*$" "$new_sops_config"; then
  echo "The SOPS config is missing the ${recovery_anchor} recipient; refusing to re-encrypt without a recovery key" >&2
  exit 1
fi

echo "Downloading $remote_env from $ssh_target as root..."
# Keep the remote command literal so the path cannot be expanded by the local
# shell before it reaches SSH.
ssh "$ssh_target" 'sudo -n cat /var/lib/ainigma/supabase/.env' > "$plain_env"
chmod 0600 "$plain_env"

for required_key in POSTGRES_PASSWORD JWT_SECRET SUPABASE_PUBLIC_URL SUPABASE_PUBLISHABLE_KEY CERTBOT_EMAIL; do
  if ! grep -q "^$required_key=" "$plain_env"; then
    echo "Downloaded .env is missing $required_key; refusing to replace local configuration" >&2
    exit 1
  fi
done

echo "Encrypting configured secret fields..."
SOPS_CONFIG="$new_sops_config" sops \
  --encrypt \
  --filename-override "nix/supabase.$environment.env" \
  --output "$new_encrypted_env" \
  "$plain_env"

if ! grep -q '^POSTGRES_PASSWORD=ENC\[' "$new_encrypted_env"; then
  echo "POSTGRES_PASSWORD was not encrypted; refusing to replace local configuration" >&2
  exit 1
fi

if ! grep -Eq '^SUPABASE_PUBLISHABLE_KEY=sb_publishable_[A-Za-z0-9_-]+$' "$new_encrypted_env"; then
  echo "SUPABASE_PUBLISHABLE_KEY must remain plaintext for the Nix web build" >&2
  exit 1
fi

chmod 0600 "$new_encrypted_env"
mv "$new_sops_config" "$sops_config"
mv "$new_encrypted_env" "$encrypted_env"

echo "Updated:"
echo "  $sops_config"
echo "  $encrypted_env"
echo
echo "Review the diff, commit both files, then deploy the NixOS configuration."
