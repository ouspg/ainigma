#!/usr/bin/env bash
# From the repository root, run nix develop .#range -c bash infra/nix/tests/range-probes.sh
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
expect() {
  local actual
  actual=$(query -f "infra/nix/scripts/range-$1.sql" | tail -n 1)
  if [[ $actual != "$2" ]]; then
    echo "Expected $1 to be $2, got $actual ($3)" >&2
    exit 1
  fi
}

# Include only columns read by the two probes. Use the actual heartbeat policy.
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
sed -n '/^create function private.worker_recent(/,/^end;$/p' supabase/schemas/core/06_task_catalog.sql | query
expect health t "fresh heartbeats"
for worker in sandbox builder ingress; do
  table=private.worker_hosts
  if [[ $worker == ingress ]]; then table=private.ingress_hosts; fi
  query -c "update $table set last_seen_at=now()-interval '1 hour' where database_login_role='ainigma_range_$worker'"
  expect health f "$worker heartbeat expired"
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

# A restricted observer would see an empty range under default-deny RLS.
# The probe must instead fail before the caller can treat this as idle.
query <<'SQL'
create role filtered_observer nologin;
grant usage on schema private to filtered_observer;
grant select on all tables in schema private to filtered_observer;
alter table private.range_runs enable row level security;
SQL
if query -c 'set local role filtered_observer' -f infra/nix/scripts/range-idle.sql > /dev/null 2>"$fixture/error"; then
  echo "An observer with filtered visibility must fail closed" >&2
  exit 1
fi
grep -q 'row-level security' "$fixture/error"
echo "Range health and idle probes passed."
