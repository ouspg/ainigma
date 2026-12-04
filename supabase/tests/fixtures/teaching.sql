-- Teaching-module helpers. Only suites for the teaching module load this file,
-- after fixtures/toolkit.sql; a core-only database has none of these objects.

create function t.external_group(p_offering text)
returns private.track_external_groups
language plpgsql stable security definer set search_path = ''
as $function$
declare
  v_group private.track_external_groups;
begin
  select external_group.* into strict v_group
  from private.track_external_groups as external_group
  where external_group.track_key = (t.offering_row(p_offering)).definition_key;
  return v_group;
end;
$function$;
