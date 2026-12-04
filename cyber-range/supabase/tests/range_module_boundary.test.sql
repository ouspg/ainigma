begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(5);

select extensions.ok(pg_catalog.to_regclass('private.tracks') is not null,
  'range loads the core track registry');
select extensions.ok(pg_catalog.to_regclass('private.track_external_groups') is null,
  'teaching track groups are absent from range');
select extensions.ok(pg_catalog.to_regclass('private.offering_access_requests') is null,
  'learner access requests are absent from range');
select extensions.ok(pg_catalog.to_regrole('ainigma_external_provisioning_worker') is null,
  'the teaching provisioning role is absent from range');
select extensions.is_empty(
  $$select 1 from private.track_releases where artifact_ref like 'ainigma-dev:test-course-%'$$,
  'development course release fixtures are absent from the range database');

select * from extensions.finish();
rollback;
