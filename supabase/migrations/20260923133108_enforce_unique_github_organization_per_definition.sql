CREATE UNIQUE INDEX course_definition_external_groups_github_org_uidx ON private.course_definition_external_groups USING btree (provider_issuer, external_group_id)
  WHERE (provider_kind = 'github'::text);
