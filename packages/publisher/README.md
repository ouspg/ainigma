# @ainigma/publisher

The `ainigma` course publisher and developer/operator CLI.

## Offering database authentication

Offering creation uses a direct PostgreSQL connection because its private RPC is
not exposed through PostgREST. Set only the dedicated publisher variable:

```sh
export AINIGMA_DATABASE_URL='postgresql://ainigma_publisher_...@127.0.0.1:15432/postgres?sslmode=disable'
vp run ainigma offering create --help
```

The login must inherit `ainigma_publisher`; the CLI does not accept the generic
`DATABASE_URL`. Generate and rotate the restricted staging login with the
independent Pulumi project described in
[`infra/pulumi/worker-logins/README.md`](../../infra/pulumi/worker-logins/README.md).
Its non-TLS URL is valid only through the documented loopback SSH tunnel. Never
use a database administrator, Supabase service-role token, or user JWT here.


## Getting started (locally)



For local development, the easiest safe workflow is an idempotent local login—not Pulumi and not `postgres`. The local Supabase database runs on port `54322`. 

Start/reset the local stack:

```sh
vp run supabase:start

# Optional: recreate the seeded users and courses
vp run supabase:reset
```

Create or rotate a restricted local publisher login:

```sh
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
   login inherit nosuperuser nocreatedb nocreaterole
   noreplication nobypassrls connection limit 5 password %L',
  :'publisher_password'
)
\gexec

grant ainigma_publisher to ainigma_publisher_local
  with inherit true, set false, admin false;
SQL
```

Export the CLI connection:

```sh
export AINIGMA_DATABASE_URL="postgresql://ainigma_publisher_local:${AINIGMA_LOCAL_PUBLISHER_PASSWORD}@127.0.0.1:54322/postgres?sslmode=disable"
```

Then create an offering using the seeded owner:

```sh
vp -C packages/publisher run ainigma offering create \
  --offering test-course-a-cli \
  --definition test-course-a \
  --code CLI-A \
  --owner 50000000-0000-0000-0000-000000000001
```

Re-running the same command should return the existing offering.
