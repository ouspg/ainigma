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
nix_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
case "$environment" in
  staging)
    ssh_alias=ainigma-staging-data
    sops_config="${nix_dir%/*}/.sops.yaml"
    anchor=ainigma
    ;;
  production)
    ssh_alias=ainigma-prod-data
    sops_config="${nix_dir%/*}/.sops.production.yaml"
    anchor=ainigma-prod
    ;;
  *)
    echo "Deployment must be staging or production" >&2
    exit 2
    ;;
esac
if (( $# > 1 )); then
  echo "Usage: $0 [staging|production] [ssh-alias]" >&2
  exit 2
fi
ssh_target="${1:-$ssh_alias}"
if [[ "$ssh_target" != *@* ]]; then
  ssh_target="${REMOTE_USER:-cloud-user}@$ssh_target"
fi

temporary_directory="$(mktemp -d)"
trap 'rm -rf "$temporary_directory"' EXIT

filename="supabase.$environment.env"
ssh_public_key="$temporary_directory/ssh_host_ed25519_key.pub"
plain_env="$temporary_directory/$filename.plain"
new_sops_config="$temporary_directory/${sops_config##*/}"
new_encrypted_env="$temporary_directory/$filename"

echo "Reading the SSH host public key from $ssh_target..."
timeout 60 ssh -- "$ssh_target" 'cat /etc/ssh/ssh_host_ed25519_key.pub' > "$ssh_public_key"
age_recipient="$(ssh-to-age -i "$ssh_public_key")"

if [[ ! "$age_recipient" =~ ^age1[[:alnum:]]+$ ]]; then
  echo "ssh-to-age returned an invalid recipient" >&2
  exit 1
fi
echo "Using age recipient: $age_recipient"

awk -v recipient="$age_recipient" -v data="&$anchor-data" -v recovery="&$anchor-recover" '
  NF == 3 && $1 == "-" && $3 ~ /^age1[[:alnum:]]+$/ {
    if ($2 == recovery) saved++
    if ($2 == data) {
      print "  - " data " " recipient
      replaced++
      next
    }
  }
  { print }
  END {
    if (replaced != 1 || saved != 1) {
      print "Expected one " data " and one " recovery " recipient in the SOPS config" > "/dev/stderr"
      exit 1
    }
  }
' "$sops_config" > "$new_sops_config"

echo "Downloading the Supabase environment from $ssh_target as root..."
timeout 60 ssh -- "$ssh_target" 'sudo -n cat /var/lib/ainigma/supabase/.env' > "$plain_env"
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
  --filename-override "nix/$filename" \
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
mv "$new_encrypted_env" "$nix_dir/$filename"

printf 'Updated:\n  %s\n  %s\n\n' "$sops_config" "$nix_dir/$filename"
echo "Review the diff, commit both files, then deploy the NixOS configuration."
