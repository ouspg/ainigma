-- Private output manifest. Download object names are immutable and
-- content-addressed inside the assignment-downloads bucket. The listing RPC
-- omits locators; the download RPC and Storage RLS each independently
-- re-authorize the learner and current ready generation.
create function private.assignment_download_object_name(
  p_generation_id uuid,
  p_output_key text,
  p_object_digest text
)
returns text
language sql immutable strict set search_path = ''
begin atomic
  select p_generation_id::text || '/' || p_output_key || '/' || p_object_digest;
end;

create table private.assignment_generation_outputs (
  output_id uuid primary key default gen_random_uuid(),
  generation_id uuid not null,
  profile_id uuid not null,
  assignment_id uuid not null,
  course_id uuid not null,
  operation_id uuid not null,
  operation_kind private.assignment_generation_operation_kind not null default 'build_assignment_artifact',
  output_key text not null check (output_key ~ '^[a-z][a-z0-9_-]{0,63}$'),
  output_kind private.assignment_generation_output_kind not null,
  download_name private.assignment_download_name,
  media_type private.assignment_download_media_type,
  object_ref text,
  object_digest text,
  size_bytes bigint,
  instruction_data jsonb,
  unique (generation_id, output_key),
  check (operation_kind = 'build_assignment_artifact'),
  check (
    (output_kind = 'download' and object_ref is not null
      and object_ref = btrim(object_ref) and char_length(object_ref) between 1 and 2048
      and object_ref !~ '[[:cntrl:]]' and private.valid_sha256_hex(object_digest)
      and object_ref = private.assignment_download_object_name(
        generation_id, output_key, object_digest
      )
      and object_digest is not null and size_bytes between 0 and 52428800
      -- Existing sealed rows predate learner-visible metadata. New rows cannot
      -- take this compatibility branch because the registration function below
      -- requires both values. Remove it after deployed rows have been backfilled.
      and ((download_name is null and media_type is null)
        or (download_name is not null and media_type is not null))
      and instruction_data is null)
    or (output_kind = 'instruction_data' and object_ref is null and object_digest is null
      and size_bytes is null and download_name is null and media_type is null
      and instruction_data is not null
      and jsonb_typeof(instruction_data) = 'object' and octet_length(instruction_data::text) <= 65536)
  ),
  foreign key (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind)
    references private.assignment_generation_operations
      (operation_id, generation_id, profile_id, assignment_id, course_id, operation_kind) on delete restrict
);
create unique index assignment_generation_outputs_download_object_ref_key
on private.assignment_generation_outputs (object_ref)
where output_kind = 'download';
create trigger assignment_generation_outputs_immutable
before update or delete on private.assignment_generation_outputs
for each row execute function private.reject_mutation();

create function private.register_assignment_generation_output(
  p_operation_id uuid, p_lease_token uuid, p_output_key text, p_output_kind text,
  p_download_name text default null, p_media_type text default null,
  p_object_ref text default null, p_object_digest text default null,
  p_size_bytes bigint default null, p_instruction_data jsonb default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $function$
declare
  v_operation private.assignment_generation_operations%rowtype;
  v_output private.assignment_generation_outputs%rowtype;
  v_output_kind private.assignment_generation_output_kind;
  v_download_name private.assignment_download_name;
  v_media_type private.assignment_download_media_type;
  v_download_count integer;
  v_download_size bigint;
begin
  begin
    v_output_kind := p_output_kind::private.assignment_generation_output_kind;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end;

  if v_output_kind is null
    or p_output_key is null
    or p_output_key !~ '^[a-z][a-z0-9_-]{0,63}$'
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_output';
  end if;

  perform 1 from private.get_assignment_work_input(p_operation_id, p_lease_token);
  select * into v_operation from private.assignment_generation_operations
  where operation_id = p_operation_id and operation_kind = 'build_assignment_artifact'
  for update;
  if not found then raise sqlstate 'PT404' using message = 'assignment_work_not_found'; end if;

  if v_output_kind = 'download' then
    begin
      v_download_name := p_download_name::private.assignment_download_name;
      v_media_type := p_media_type::private.assignment_download_media_type;
    exception
      when check_violation then
        raise sqlstate 'PT400' using message = 'invalid_assignment_download_metadata';
    end;

    if v_download_name is null
      or v_media_type is null
      or p_object_digest is null
      or not private.valid_sha256_hex(p_object_digest)
      or p_object_ref is distinct from private.assignment_download_object_name(
        v_operation.generation_id, p_output_key, p_object_digest
      )
      or p_size_bytes is null
      or p_size_bytes not between 0 and 52428800
      or p_instruction_data is not null
    then
      raise sqlstate 'PT400' using message = 'invalid_assignment_download';
    end if;
  elsif p_download_name is not null
    or p_media_type is not null
    or p_object_ref is not null
    or p_object_digest is not null
    or p_size_bytes is not null
    or p_instruction_data is null
    or jsonb_typeof(p_instruction_data) <> 'object'
    or octet_length(p_instruction_data::text) > 65536
  then
    raise sqlstate 'PT400' using message = 'invalid_assignment_instruction_output';
  end if;

  -- Matching retries remain successful even after the generation has reached
  -- its output limits. Conflicting retries cannot replace sealed metadata.
  select * into v_output
  from private.assignment_generation_outputs as output
  where output.generation_id = v_operation.generation_id
    and output.output_key = p_output_key;
  if found then
    if v_output.output_kind is distinct from v_output_kind
      or v_output.download_name is distinct from v_download_name
      or v_output.media_type is distinct from v_media_type
      or v_output.object_ref is distinct from p_object_ref
      or v_output.object_digest is distinct from p_object_digest
      or v_output.size_bytes is distinct from p_size_bytes
      or v_output.instruction_data is distinct from p_instruction_data
    then
      raise sqlstate 'PT409' using message = 'assignment_output_conflict';
    end if;
    return v_output.output_id;
  end if;

  if v_output_kind = 'download' then
    select count(*)::integer, coalesce(sum(output.size_bytes), 0)::bigint
    into v_download_count, v_download_size
    from private.assignment_generation_outputs as output
    where output.generation_id = v_operation.generation_id
      and output.output_kind = 'download';

    if v_download_count >= 16 then
      raise sqlstate 'PT400' using message = 'assignment_download_count_exceeded';
    end if;
    if v_download_size + p_size_bytes > 209715200 then
      raise sqlstate 'PT400' using message = 'assignment_download_total_size_exceeded';
    end if;
  end if;

  insert into private.assignment_generation_outputs (
    generation_id, profile_id, assignment_id, course_id, operation_id,
    output_key, output_kind, download_name, media_type, object_ref, object_digest,
    size_bytes, instruction_data
  ) values (v_operation.generation_id, v_operation.profile_id, v_operation.assignment_id,
    v_operation.course_id, v_operation.operation_id, p_output_key, v_output_kind,
    v_download_name, v_media_type, p_object_ref, p_object_digest, p_size_bytes,
    p_instruction_data)
  returning * into v_output;
  return v_output.output_id;
end
$function$;

create function public.get_my_assignment_outputs(p_assignment_id uuid)
returns table (
  generation_id uuid,
  output_id uuid,
  output_key text,
  output_kind private.assignment_generation_output_kind,
  download_name text,
  media_type text,
  object_digest text,
  size_bytes bigint,
  instruction_data jsonb
)
language plpgsql stable security definer set search_path = ''
as $function$
declare v_profile_id uuid := private.current_profile_id();
begin
  if not exists (
    select 1 from private.assignments as assignment
    join public.course_memberships as membership on membership.course_id = assignment.course_id
      and membership.profile_id = v_profile_id and membership.role = 'learner' and membership.status = 'active'
    where assignment.id = p_assignment_id
  ) then raise sqlstate 'PT404' using message = 'assignment_not_found'; end if;
  return query
  select output.generation_id, output.output_id, output.output_key, output.output_kind,
    case when output.output_kind = 'download'
      then coalesce(output.download_name::text, output.output_key)
    end,
    case when output.output_kind = 'download'
      then coalesce(output.media_type::text, 'application/octet-stream')
    end,
    output.object_digest, output.size_bytes, output.instruction_data
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact on artifact.generation_id = output.generation_id
  join private.assignments as assignment
    on assignment.id = output.assignment_id
   and assignment.assignment_version_id = generation.assignment_version_id
   and assignment.availability = 'enabled'
  join public.courses as course
    on course.id = output.course_id
   and course.status = 'published'
  where output.profile_id = v_profile_id and output.assignment_id = p_assignment_id
    and generation.slot = 'current' and generation.status = 'ready'
  order by output.output_key;
end
$function$;

create function public.get_my_assignment_download(p_assignment_id uuid, p_output_id uuid)
returns table (
  output_id uuid,
  output_key text,
  download_name text,
  media_type text,
  object_ref text,
  object_digest text,
  size_bytes bigint
)
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_profile_id uuid := private.current_profile_id();
begin
  return query
  select output.output_id,
         output.output_key,
         coalesce(output.download_name::text, output.output_key),
         coalesce(output.media_type::text, 'application/octet-stream'),
         output.object_ref,
         output.object_digest,
         output.size_bytes
  from private.assignment_generation_outputs as output
  join private.assignment_generations as generation
    on generation.generation_id = output.generation_id
  join private.assignment_generation_artifacts as artifact
    on artifact.generation_id = output.generation_id
  join private.assignments as assignment
    on assignment.id = output.assignment_id
   and assignment.assignment_version_id = generation.assignment_version_id
   and assignment.availability = 'enabled'
  join public.courses as course
    on course.id = output.course_id
   and course.status = 'published'
  join public.course_memberships as membership
    on membership.course_id = output.course_id
   and membership.profile_id = v_profile_id
   and membership.role = 'learner'
   and membership.status = 'active'
  where output.output_id = p_output_id
    and output.assignment_id = p_assignment_id
    and output.output_kind = 'download'
    and output.profile_id = v_profile_id
    and generation.slot = 'current'
    and generation.status = 'ready';

  if not found then
    raise sqlstate 'PT404' using message = 'assignment_output_not_found';
  end if;
end
$function$;

comment on function public.get_my_assignment_download(uuid, uuid) is
  'Authorize one learner-owned download from the current ready generation and return its private storage locator to the delivery layer.';
