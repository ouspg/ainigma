export AINIGMA_LOCAL_PUBLISHER_PASSWORD="$(openssl rand -hex 24)"

psql postgresql://postgres:postgres@127.0.0.1:54322/postgres <<'SQL'
\set ON_ERROR_STOP on
\getenv publisher_password AINIGMA_LOCAL_PUBLISHER_PASSWORD

select format(
  'create role ainigma_publisher_local login inherit password %L',
  :'publisher_password'
)
where not exists (
  select 1 from pg_roles where rolname = 'ainigma_publisher_local'
)
\gexec

select format(
  'alter role ainigma_publisher_local
   login inherit connection limit 5 password %L',
  :'publisher_password'
)
\gexec

grant ainigma_publisher to ainigma_publisher_local
  with inherit true, set false, admin false;
SQL


export AINIGMA_DATABASE_URL="postgresql://ainigma_publisher_local:${AINIGMA_LOCAL_PUBLISHER_PASSWORD}@127.0.0.1:54322/postgres?sslmode=disable"

vp -C packages/publisher run ainigma offering create \
  --offering autumn-2026 \
  --definition software-hardware-security \
  --code IC00AJ74 \
  --owner 50000000-0000-0000-0000-000000000001 \
  --verification external_membership \
  --github-organization-id 320458245 \
  --github-organization ainigma-test \
  --github-template-owner ouspg \
  --github-template-repository SoftwareHardwareSec-template \
  --github-email-domain nicce.dev
