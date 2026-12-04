-- Repeatable staging bootstrap for a offering that follows the web
-- deployment's latest authored content. Run with psql after the owner has
-- signed in once through Supabase Auth:
--
-- psql "$DATABASE_URL" \
--   -v offering_key=software-hardware-security-staging \
--   -v track_key=software-hardware-security \
--   -v offering_code=IC00AJ74 \
--   -v owner_auth_user_id=00000000-0000-0000-0000-000000000000 \
--   -f supabase/snippets/provision-live-offering.sql

\set ON_ERROR_STOP on

begin;
set local role ainigma_publisher;

select private.provision_teaching_offering(
  p_offering_key => :'offering_key',
  p_track_key => :'track_key',
  p_code => :'offering_code',
  p_owner_auth_user_id => :'owner_auth_user_id'::uuid
);

commit;
