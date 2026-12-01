begin;
\ir fixtures/toolkit.sql
select extensions.plan(10);

select t.new_person('projectionParticipant', 'projection@auth-refactor.example.test');
select t.remember('projection_profile', t.profile('projectionParticipant')::text);
select t.remember('projection_offering',
  (select id::text from public.offerings where track_key = (t.offering_row('a')).definition_key and offering_key = (t.offering_row('a')).offering_key));
select t.remember('projection_owner',
  (select profile_id::text from public.offering_memberships where offering_id = t.id('projection_offering') and role = 'owner'));
select t.is('projectionParticipant',
  $$select jsonb_array_length(public.get_my_learning_workspace()->'activity')$$, 0,
  'an empty workspace has no activity');
select t.is('projectionParticipant',
  $$select (public.get_my_learning_workspace()->>'activity_has_more')::boolean$$, false,
  'an empty workspace has no older activity');
select t.act('ainigma_maintenance',
  $$select private.add_offering_membership(t.id('projection_offering'),
  t.id('projection_profile'), 'participant',
  t.id('projection_owner'), 'projection test membership')$$);
select t.act('ainigma_maintenance',
  $sql$do $events$
  begin
    for event_number in 1..49 loop
      perform private.transition_offering_membership(t.id('projection_offering'),
        t.id('projection_profile'), 'participant', 'suspended',
        t.id('projection_owner'), 'projection test suspension');
      perform private.transition_offering_membership(t.id('projection_offering'),
        t.id('projection_profile'), 'participant', 'active',
        t.id('projection_owner'), 'projection test reactivation');
    end loop;
  end
  $events$$sql$);
select t.is('projectionParticipant',
  $$select jsonb_array_length(public.get_my_learning_workspace()->'activity')$$, 50,
  'exactly fifty events produce a full initial page');
select t.is('projectionParticipant',
  $$select (public.get_my_learning_workspace()->>'activity_has_more')::boolean$$, false,
  'a full page alone does not imply older activity');
select t.is('projectionParticipant',
  $$select (public.get_my_learning_workspace()->'activity') is not distinct from ((select jsonb_agg(to_jsonb(activity) order by event_id desc) from public.list_my_activity(null, 50) as activity))$$,
  true, 'workspace activity preserves the existing activity RPC fields and ordering');
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(t.id('projection_offering'),
  t.id('projection_profile'), 'participant', 'suspended',
  t.id('projection_owner'), 'projection test suspension')$$);
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(t.id('projection_offering'),
  t.id('projection_profile'), 'participant', 'active',
  t.id('projection_owner'), 'projection test reactivation')$$);
select t.remember('projection_events',
  (select array_agg(event_id)::text from private.participant_activity_events where profile_id = t.id('projection_profile')));
select t.is('projectionParticipant',
  $$select jsonb_array_length(public.get_my_learning_workspace()->'activity')$$, 50,
  'fifty-one events still return only fifty initial rows');
select t.is('projectionParticipant',
  $$select (public.get_my_learning_workspace()->>'activity_has_more')::boolean$$, true,
  'the lookahead row identifies older activity');
select t.is('projectionParticipant',
  $$select count(*) from public.list_my_activity(
  (public.get_my_learning_workspace()->'activity'->49->>'event_id')::bigint, 51)$$,
  1::bigint, 'the existing cursor loads the older event without repeating the initial page');
select t.is('memberCourseA',
  $$select not exists (
    select 1 from public.list_my_activity(null, 100)
    where event_id = any(t.ref('projection_events')::bigint[])
  )$$,
  true, 'another participant in the same offering cannot see these activity events');
select t.denied('authenticated_without_subject',
  $$select public.get_my_learning_workspace()$$, 'PT401', 'authentication_required',
  'workspace reads verify identity independently of web middleware');

select * from extensions.finish();
rollback;