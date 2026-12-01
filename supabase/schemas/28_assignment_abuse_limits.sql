-- Small rolling windows, independent of generation/answer retention. New
-- generation requests and non-correct submissions consume a slot. Call after
-- authorization; scoring checks admission before inspecting the answer and
-- consumes a slot only after a non-correct verdict. Replays never consume one.
create table private.assignment_request_limits (
  profile_id uuid not null references public.profiles(id) on delete restrict,
  scope_key text not null,
  recent_requests timestamptz[] not null default '{}',
  primary key (profile_id, scope_key),
  check (scope_key = 'generation' or scope_key ~ '^submission:[0-9a-f-]{36}$'),
  check (cardinality(recent_requests) <= 6)
);

create function private.consume_assignment_request_limit(
  p_profile_id uuid,
  p_assignment_id uuid default null,
  p_consume boolean default true
)
returns void
language plpgsql
set search_path = ''
as $function$
declare
  v_scope text := case when p_assignment_id is null then 'generation'
    else 'submission:' || p_assignment_id::text end;
  v_limit integer := case when p_assignment_id is null then 6 else 2 end;
  v_window interval := case when p_assignment_id is null then interval '1 hour' else interval '1 minute' end;
  v_recent timestamptz[];
  v_now timestamptz;
begin
  insert into private.assignment_request_limits(profile_id, scope_key)
  values (p_profile_id, v_scope) on conflict do nothing;
  select recent_requests into v_recent from private.assignment_request_limits
  where profile_id = p_profile_id and scope_key = v_scope for update;
  v_now := clock_timestamp();
  select coalesce(array_agg(requested_at), '{}'::timestamptz[]) into v_recent
  from unnest(v_recent) as request(requested_at)
  where requested_at > v_now - v_window;
  if cardinality(v_recent) >= v_limit then
    raise sqlstate 'PT429' using message = 'assignment_request_rate_limited';
  end if;
  if p_consume then
    update private.assignment_request_limits
    set recent_requests = array_append(v_recent, v_now)
    where profile_id = p_profile_id and scope_key = v_scope;
  end if;
end
$function$;
