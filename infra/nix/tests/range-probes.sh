#!/usr/bin/env bash
# From the repository root, run ./ainigma dev exec bash infra/nix/tests/range-probes.sh
# Use only a disposable PostgreSQL cluster on a private peer-authenticated socket.
set -euo pipefail
umask 077
fixture=$(mktemp -d /tmp/ainigma-probes.XXXXXXXX)
cleanup() {
  if [[ -f $fixture/db/postmaster.pid ]]; then
    pg_ctl -D "$fixture/db" -m fast -w -t 10 stop >/dev/null
  fi
  rm -rf -- "$fixture"
}
trap cleanup EXIT
timeout 20s initdb -D "$fixture/db" --auth-local=peer --auth-host=reject --no-locale -E UTF8 >/dev/null
pg_ctl -D "$fixture/db" -l "$fixture/log" -w -t 10 -o "-h '' -k $fixture -p 55981" start >/dev/null
query() {
  env -i PATH="$PATH" timeout 10s psql -XqwAt -1 -v ON_ERROR_STOP=1 -h "$fixture" -p 55981 -d postgres "$@"
}
probe_sql() {
  sed "s/{revision}/repeat('a',40)/" "infra/nix/scripts/range-$1.sql"
}
expect() {
  local actual
  actual=$(probe_sql "$1" | query | tail -n 1)
  if [[ $actual != "$2" ]]; then
    echo "Expected $1 to be $2, got $actual ($3)" >&2
    exit 1
  fi
}

# Include only columns read by the probes. Load the production policies below.
query <<'SQL'
create schema private;
create table private.range_runs(status text);
create table private.range_runner_leases(id text);
create table private.task_generation_operations(status text);
create table private.task_instances(state text);
create table private.task_instance_control_operations(status text);
create table private.ingress_sessions(state text);
create table private.worker_hosts(worker_host_id int, database_login_role text, worker_kind text,
    status text, current_process_generation uuid, last_seen_at timestamptz);
create table private.worker_task_support(worker_host_id int, task_backend text, labels jsonb);
create table private.managed_track_members(scope_key text, track_key text);
create table private.worker_release_registrations(worker_host_id int, process_generation uuid, release_digest text);
create table private.range_historical_registrations(worker_host_id int, release_digest text);
create table private.range_manifests(digest text, track_key text, source_revision text);
create table private.ingress_hosts(ingress_host_id int, database_login_role text,
    status text, current_process_generation uuid, last_seen_at timestamptz);
create table private.worker_ingress_endpoints(endpoint_id int, worker_host_id int, enabled boolean, transport text);
create table private.ingress_allowed_worker_endpoints(ingress_host_id int, endpoint_id int);
insert into private.worker_hosts values
    (1,'ainigma_range_sandbox','instance_worker','active',gen_random_uuid(),now()),
    (2,'ainigma_range_builder','artifact_builder','active',gen_random_uuid(),now());
insert into private.ingress_hosts values (3,'ainigma_range_ingress','active',gen_random_uuid(),now());
insert into private.worker_ingress_endpoints values (4,1,true,'local_unix');
insert into private.ingress_allowed_worker_endpoints values (3,4);
SQL
sed -n -e '/^create function private.worker_recent(/,/^end;$/p' \
  -e '/^create function private.builder_supports_track(/,/^end;$/p' supabase/schemas/core/06_task_catalog.sql | query
sed -n '/^create view private.range_current_inventories /,/^);$/p' \
  cyber-range/supabase/schemas/range/50_registration.sql | query

query <<'SQL'
insert into private.worker_hosts values (5,'other_builder','artifact_builder','active',gen_random_uuid(),now());
insert into private.worker_task_support values
    (2,'instance','{"source_catalog":"range"}'),(5,'instance','{"source_catalog":"range"}');
insert into private.managed_track_members values ('range','first'),('range','second');
insert into private.range_manifests values
    ('one','first',repeat('a',40)), ('two','second',repeat('a',40)), ('old','first',repeat('b',40));
insert into private.worker_release_registrations
  select 5,current_process_generation,'one' from private.worker_hosts where worker_host_id=5;
SQL
expect catalog f "only another builder is ready"
query <<'SQL'
insert into private.worker_release_registrations
  select 2,current_process_generation,'old' from private.worker_hosts where worker_host_id=2;
insert into private.range_historical_registrations values (2,'old');
insert into private.worker_release_registrations values (2,gen_random_uuid(),'one');
SQL
expect catalog f "only historical and superseded registrations"
query <<'SQL'
update private.worker_release_registrations set process_generation =
    (select current_process_generation from private.worker_hosts where worker_host_id=2)
    where worker_host_id=2;
insert into private.worker_release_registrations
  select 2,current_process_generation,'two' from private.worker_hosts where worker_host_id=2;
SQL
expect catalog t "all current inventories match, historical revision ignored"
query -c "delete from private.range_historical_registrations"
expect catalog f "mixed revisions"
query -c "delete from private.range_manifests where digest='old'"
expect catalog f "missing manifest"
query -c "delete from private.worker_release_registrations where release_digest='old'"
query -c "delete from private.managed_track_members where track_key='second'"
expect catalog f "one inventory outside the builder scope"
query -c "insert into private.managed_track_members values ('range','second')"
query -c "update private.worker_hosts set status='disabled' where worker_host_id=2"
expect catalog f "disabled builder"
query -c "update private.worker_hosts set status='active' where worker_host_id=2"
expect catalog t "builder re-enabled"

expect health t "fresh heartbeats"
for worker in sandbox builder ingress; do
  table=private.worker_hosts
  if [[ $worker == ingress ]]; then table=private.ingress_hosts; fi
  query -c "update $table set last_seen_at=now()-interval '1 hour' where database_login_role='ainigma_range_$worker'"
  expect health f "$worker heartbeat expired"
  if [[ $worker == builder ]]; then expect catalog f "stale builder"; fi
  query -c "update $table set last_seen_at=now() where database_login_role='ainigma_range_$worker'"
  expect health t "$worker recovered"
done
query -c 'update private.worker_ingress_endpoints set enabled=false'
expect health f "route disabled"

for state in range_runs:running range_runner_leases:leased \
  task_generation_operations:{queued,claimed} task_instances:{provisioning,ready,cleanup_pending} \
  task_instance_control_operations:{queued,claimed} ingress_sessions:{reserved,active,closing}; do
  table="private.${state%:*}"
  query -c "insert into $table values ('${state#*:}')"
  expect idle f "$state"
  query -c "truncate $table"
done
query <<'SQL'
insert into private.range_runs values ('cancelled'),('expired'),('completed');
insert into private.task_instances values ('stopped');
insert into private.task_generation_operations values ('completed'),('failed'),('cancelled');
insert into private.task_instance_control_operations values ('completed'),('cancelled');
insert into private.ingress_sessions values ('closed');
SQL
expect idle t "terminal rows"

# Mimic an API transaction that passed the gate before maintenance. Commit
# only after the drain is waiting, so a stale snapshot would report idle.
query >/dev/null <<'SQL' &
select pg_advisory_xact_lock_shared(1396786247, 1);
insert into private.range_runs values ('running');
do $$
begin
  for attempt in 1..250 loop
    if exists (select from pg_locks where locktype = 'advisory' and not granted) then return; end if;
    perform pg_sleep(0.02);
  end loop;
  raise exception 'idle probe did not wait for the admission';
end
$$;
SQL
admission=$!
for _ in {1..100}; do
  if [[ $(query -c "select exists(select from pg_locks where locktype='advisory' and granted)") == t ]]; then
    break
  fi
  sleep 0.02
done
expect idle f "admission committed while waiting"
wait "$admission"

# Filtered visibility can hide active work or mismatched revisions.
query <<'SQL'
create role filtered_observer nologin;
grant usage on schema private to filtered_observer;
grant select on all tables in schema private to filtered_observer;
alter table private.range_runs enable row level security;
alter table private.worker_release_registrations enable row level security;
SQL
for probe in idle catalog; do
  if probe_sql "$probe" | query -c 'set local role filtered_observer' -f - > /dev/null 2>"$fixture/error"; then
    echo "An observer with filtered visibility must fail closed for $probe" >&2
    exit 1
  fi
  grep -q 'row-level security' "$fixture/error"
done
echo "Range health, catalog and idle probes passed."
