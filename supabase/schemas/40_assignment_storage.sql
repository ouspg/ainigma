-- Supabase Storage authorization for immutable assignment downloads.
--
-- The worker uses a dedicated JWT role which can only insert. Its signed
-- worker_login claim must identify the same active artifact-builder host that
-- currently owns the generation's unexpired build lease. Learners use their
-- normal Auth JWT and may GET or sign only an output registered for their
-- current, ready generation. Bucket listing, mutation, and deletion have no
-- policy.

create function private.can_upload_assignment_download_object(
  p_bucket_id text,
  p_object_name text
)
returns boolean
language sql stable security definer set search_path = ''
begin atomic
  select coalesce(
    p_bucket_id = 'assignment-downloads'
    and p_object_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[a-z][a-z0-9_-]{0,63}/[0-9a-f]{64}$'
    and exists (
      select 1
      from private.assignment_generation_operations as operation
      join private.assignment_generations as generation
        on generation.generation_id = operation.generation_id
       and generation.profile_id = operation.profile_id
       and generation.assignment_id = operation.assignment_id
       and generation.course_id = operation.course_id
      join private.worker_hosts as host
        on host.worker_host_id = operation.worker_host_id
      where operation.operation_kind = 'build_assignment_artifact'
        and operation.status = 'claimed'
        and operation.lease_expires_at > statement_timestamp()
        and operation.process_generation = host.current_process_generation
        and host.status = 'active'
        and host.worker_kind = 'artifact_builder'
        and host.database_login_role::text = (auth.jwt() ->> 'worker_login')
        and generation.slot = 'pending'
        and generation.status = 'pending'
        and p_object_name = private.assignment_download_object_name(
          generation.generation_id,
          split_part(p_object_name, '/', 2),
          split_part(p_object_name, '/', 3)
        )
    ),
    false
  );
end;

create function private.can_download_assignment_object(
  p_bucket_id text,
  p_object_name text
)
returns boolean
language sql stable security definer set search_path = ''
begin atomic
  select coalesce(
    p_bucket_id = 'assignment-downloads'
    and exists (
      select 1
      from private.assignment_generation_outputs as output
      join private.assignment_generations as generation
        on generation.generation_id = output.generation_id
       and generation.profile_id = output.profile_id
       and generation.assignment_id = output.assignment_id
       and generation.course_id = output.course_id
      join private.assignment_generation_artifacts as artifact
        on artifact.generation_id = output.generation_id
       and artifact.profile_id = output.profile_id
       and artifact.assignment_id = output.assignment_id
       and artifact.course_id = output.course_id
      join private.assignments as assignment
        on assignment.id = output.assignment_id
       and assignment.assignment_version_id = generation.assignment_version_id
       and assignment.availability = 'enabled'
      join public.courses as course
        on course.id = output.course_id
       and course.status = 'published'
      join private.auth_user_links as auth_link
        on auth_link.profile_id = output.profile_id
       and auth_link.auth_user_id = private.request_auth_user_id()
      join public.course_memberships as membership
        on membership.course_id = output.course_id
       and membership.profile_id = output.profile_id
       and membership.role = 'learner'
       and membership.status = 'active'
      where output.output_kind = 'download'
        and output.object_ref = p_object_name
        and generation.slot = 'current'
        and generation.status = 'ready'
    ),
    false
  );
end;

create policy assignment_downloads_worker_upload
on storage.objects
for insert
to ainigma_artifact_storage_uploader
with check (
  bucket_id = 'assignment-downloads'
  and private.can_upload_assignment_download_object(bucket_id, name)
);

create policy assignment_downloads_learner_download
on storage.objects
for select
to authenticated
using (
  bucket_id = 'assignment-downloads'
  and storage.allow_any_operation(
    array['object.get_authenticated_info', 'object.get_authenticated', 'object.sign']
  )
  and private.can_download_assignment_object(bucket_id, name)
);
