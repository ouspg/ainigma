# Sourced by the local API and provider provisioning launchers. The fixture
# supplies only a default UUID. Supabase still authenticates and authorizes it.
if [[ ! -v RANGE_CATALOG_OWNER ]]; then
  RANGE_CATALOG_OWNER=$(jq -er '
    [.[] | select(.key == "staff") | .userId] | select(length == 1) | .[0]
  ' supabase/dev-personas.json)
fi
if [[ ! $RANGE_CATALOG_OWNER =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
  echo "RANGE_CATALOG_OWNER must be an operator UUID" >&2
  exit 2
fi
export RANGE_CATALOG_OWNER
