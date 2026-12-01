begin;
\ir fixtures/toolkit.sql

select extensions.plan(9);

-- Participant activity reaches the browser as private Broadcast messages on the
-- topic `user:<auth user id>`. Realtime sets `realtime.topic` to the channel a
-- client joins and evaluates the policy as that client. These probes run the
-- same policy as every actor and try each way a caller could reach another
-- person's messages.
create function t.read_messages(p_joined_topic text, p_message_topic text, p_extension text)
returns setof jsonb language plpgsql security invoker set search_path = ''
as $function$
begin
  perform pg_catalog.set_config('realtime.topic', coalesce(p_joined_topic, ''), true);
  return query
  select pg_catalog.to_jsonb(message) from realtime.messages as message
  where message.topic = p_message_topic and message.extension = p_extension;
end;
$function$;

select realtime.send(jsonb_build_object('probe', person), 'activity_changed',
  'user:' || t.user_id(person), true)
from unnest(array['memberCourseA', 'memberCourseB']) as person;
insert into realtime.messages (topic, extension, payload, event, private)
values ('user:' || t.user_id('memberCourseA'), 'presence', '{}', 'presence', true);

select t.visible_only(
  $$select * from t.read_messages('user:' || t.user_id('memberCourseA'),
    'user:' || t.user_id('memberCourseA'), 'broadcast')$$,
  array['memberCourseA', 'service_role'],
  'only the owner of a topic, and the service role, can join it and read its broadcasts');

-- Joined to one's own topic, a caller must still not read another topic's rows.
select t.visible_only(
  $$select * from t.read_messages('user:' || auth.uid()::text,
    'user:' || t.user_id('memberCourseA'), 'broadcast')$$,
  array['memberCourseA', 'service_role'],
  'a caller joined to their own topic cannot read another person''s broadcasts');

select t.visible_only(
  $$select * from t.read_messages(upper('user:' || t.user_id('memberCourseA')),
    'user:' || t.user_id('memberCourseA'), 'broadcast')$$,
  array['service_role'],
  'a topic is matched exactly, so a case variant reaches nobody''s broadcasts');

select t.visible_only(
  $$select * from t.read_messages(null, 'user:' || t.user_id('memberCourseA'), 'broadcast')$$,
  array['service_role'],
  'without a joined topic nobody but the service role reads broadcasts');

select t.visible_only(
  $$select * from t.read_messages('user:' || t.user_id('memberCourseA'),
    'user:' || t.user_id('memberCourseA'), 'presence')$$,
  array['service_role'],
  'presence messages are not part of the activity channel');

-- No browser caller may write to the channel: Realtime's own broadcast-from-
-- client path inserts into this table under the same policies.
select t.visible_only(
  $$insert into realtime.messages (topic, extension, payload, event, private)
    values ('user:' || t.user_id('memberCourseA'), 'broadcast', '{"forged": true}', 'activity_changed', true)
    returning id$$,
  array['service_role'],
  'nobody but the service role can send a broadcast to another person');

select t.visible_only(
  $$insert into realtime.messages (topic, extension, payload, event, private)
    values ('user:' || coalesce(auth.uid()::text, 'service'), 'broadcast', '{"forged": true}',
      'activity_changed', true)
    returning id$$,
  array['service_role'],
  'a browser caller cannot send a broadcast even to their own topic');

select t.visible_only(
  $$update realtime.messages set payload = '{"forged": true}'
    where topic = 'user:' || t.user_id('memberCourseA') returning id$$,
  array['service_role'],
  'nobody but the service role can alter a delivered broadcast');

select t.visible_only(
  $$delete from realtime.messages where topic = 'user:' || t.user_id('memberCourseA') returning id$$,
  '{}',
  'nobody can delete a delivered broadcast');

select * from extensions.finish();
rollback;
