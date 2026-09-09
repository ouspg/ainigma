CREATE POLICY "courses_select_external_provisioning" ON "public"."courses"
  FOR SELECT
  TO "ainigma_external_provisioning_worker"
  USING ((EXISTS ( SELECT 1
   FROM private.course_definition_external_groups organization
  WHERE (organization.course_definition_key = courses.course_definition_key))));
